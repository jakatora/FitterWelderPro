// Tolerancje spoola — kontrola wymiarów prefabrykatu przed wysyłką na
// budowę: nowy protokół, „następny spool z serii” (kopia wymiarów z
// rysunku bez pomiarów) i historia protokołów (SharedPreferences, bez zmian
// schematu bazy).

import '../../widgets/workshop_app_bar.dart';
import 'dart:async';

import 'package:flutter/material.dart';
import '../../widgets/workspace_body.dart';
import 'package:uuid/uuid.dart';

import '../../domain/spool_check/spool_check.dart';
import '../../domain/spool_check/spool_check_text.dart';
import '../../i18n/app_language.dart';
import '../../services/owned_prefs.dart';
import '../../services/help_search.dart' show normalizeForSearch;
import '../../theme/app_theme.dart';
import '../quotes/quote_widgets.dart' show QuoteNotice, QuoteSection;
import 'spool_check_edit_page.dart';
import 'spool_check_store.dart';
import '../../widgets/local_record_scope.dart';

class SpoolCheckPage extends StatelessWidget {
  const SpoolCheckPage({
    super.key,
    this.store,
    this.now = DateTime.now,
    this.newId,
    this.shareText = spoolCheckDefaultShareText,
  });

  final SpoolCheckStore? store;
  final DateTime Function() now;

  /// Identyfikator nowego protokołu / pozycji — wstrzykiwany w testach.
  final String Function()? newId;
  final SpoolCheckShareText shareText;

  @override
  Widget build(BuildContext context) => LocalRecordScope(
        builder: (_, session) => _SpoolCheckBody(
          session: session,
          store: store ??
              SpoolCheckStore(
                  prefs: () => OwnedPrefs.instance(session.captureOwner)),
          now: now,
          newId: newId,
          shareText: shareText,
        ),
      );
}

class _SpoolCheckBody extends StatefulWidget {
  const _SpoolCheckBody({
    required this.session,
    required this.store,
    required this.now,
    required this.newId,
    required this.shareText,
  });

  final LocalRecordSession session;
  final SpoolCheckStore store;
  final DateTime Function() now;
  final String Function()? newId;
  final SpoolCheckShareText shareText;

  @override
  State<_SpoolCheckBody> createState() => _SpoolCheckPageState();
}

enum _ItemAction { duplicate, delete }

class _SpoolCheckPageState extends State<_SpoolCheckBody> {
  List<SpoolCheck>? _items;
  bool _loadFailed = false;
  final _search = TextEditingController();
  bool _review = false;
  bool _copying = false;

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  void _clearFilters() {
    _search.clear();
    _review = false;
  }

  List<SpoolCheck> _filtered(List<SpoolCheck> items) {
    final query = normalizeForSearch(_search.text)
        .replaceAllMapped(RegExp(r'\bdn\s+(\d+)\b'), (m) => 'dn${m[1]}');
    final words = query.split(' ').where((s) => s.isNotEmpty).toList();
    if (words.isEmpty && !_review) return items;
    return items.where((check) {
      if (_review && check.evaluate().overall == SpoolOverall.ok) return false;
      if (words.isEmpty) return true;
      final data = normalizeForSearch(
          '${check.spoolNo} ${check.isoNo} ${check.drawingNo} ${check.revision} '
          '${check.date} ${check.dn ?? ''}');
      return words.every((word) => RegExp(r'^dn\d+$').hasMatch(word)
          ? word == 'dn${check.dn}'
          : data.contains(word));
    }).toList();
  }

  /// Ostatni odczyt coś odrzucił (baner do końca wizyty na ekranie).
  SpoolCheckLoad? _damage;

  @override
  void initState() {
    super.initState();
    unawaited(_reload());
  }

  Future<void> _reload() async {
    try {
      final load = await widget.store.loadReport();
      if (!mounted || !widget.session.isCurrent) return;
      setState(() {
        _items = load.checks;
        if (load.checks.isEmpty) _clearFilters();
        _loadFailed = false;
        if (load.damaged) _damage = load;
      });
    } catch (e) {
      debugPrint('[spool_check] load failed: $e');
      if (!mounted || !widget.session.isCurrent) return;
      setState(() {
        _items = const [];
        _loadFailed = true;
      });
    }
  }

  String _id() => widget.newId?.call() ?? const Uuid().v4();

  /// Historia pełna — nowego protokołu nie da się zapisać; mówimy to od
  /// razu, zamiast otwierać formularz, który się nie zapisze.
  bool _refuseWhenFull() {
    if ((_items?.length ?? 0) < SpoolCheckStore.maxEntries) return false;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        key: const ValueKey('sc-store-full'),
        content: Text(context.tr(
          pl: 'Historia pełna (${SpoolCheckStore.maxEntries} protokołów) — '
              'udostępnij i usuń stare protokoły, żeby dodać nowy.',
          en: 'History full (${SpoolCheckStore.maxEntries} records) — share '
              'and delete old records to add a new one.',
        )),
      ));
    return true;
  }

  void _showUnavailable() {
    if (!mounted || !widget.session.isCurrent) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        key: const ValueKey('sc-store-unavailable'),
        content: Text(spoolStoreUnavailableText(context)),
      ));
  }

  Future<void> _open(SpoolCheck check) async {
    if (!widget.session.isCurrent) return;
    await Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => LocalRecordScope(
          originSession: widget.session,
          restartOnAccountChange: false,
          builder: (_, session) => SpoolCheckEditPage(
                initial: check,
                store: widget.store,
                session: session,
                now: widget.now,
                shareText: widget.shareText,
                newId: widget.newId,
              )),
    ));
    if (!mounted || !widget.session.isCurrent) return;
    await _reload();
    if (!mounted || !widget.session.isCurrent) return;
    // Keep an edited or newly copied record in view if its status or number changed.
    final list = _items ?? const <SpoolCheck>[];
    if (list.any((c) => c.id == check.id) &&
        !_filtered(list).any((c) => c.id == check.id)) {
      setState(_clearFilters);
    }
  }

  Future<void> _new() async {
    if (!widget.session.isCurrent) return;
    if (_refuseWhenFull()) return;
    // Zapis uszkodzony bez kopii — formularz by się nie zapisał.
    if (_damage?.backupFailed ?? false) {
      _showUnavailable();
      return;
    }
    if (_items == null || _loadFailed || _copying) return;
    await _open(SpoolCheck.blank(id: _id(), now: widget.now()));
  }

  /// Następny spool z serii: nagłówek, tolerancje i wymiary z rysunku
  /// zostają, pomiary — nie.
  Future<void> _duplicate(SpoolCheck source) async {
    if (!widget.session.isCurrent) return;
    if (_refuseWhenFull()) return;
    if (_copying) return;
    _copying = true;
    try {
      await _copyAndOpen(source);
    } finally {
      _copying = false;
    }
  }

  Future<void> _copyAndOpen(SpoolCheck source) async {
    final copy = source.duplicateFor(
        newId: _id(), now: widget.now(), itemId: (_) => _id());
    try {
      await widget.store.upsert(copy);
    } on SpoolCheckStoreUnavailable {
      // Zapis uszkodzony bez kopii — nic nie zapisano; nie otwieramy
      // formularza, który by się nie zapisał.
      _showUnavailable();
      return;
    } catch (e) {
      debugPrint('[spool_check] duplicate save failed: $e');
      if (mounted && widget.session.isCurrent) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          key: const ValueKey('sc-duplicate-failed'),
          content: Text(context.tr(
            pl: 'Nie udało się zapisać kopii. Protokół nie został otwarty.',
            en: 'Could not save the copy. The record was not opened.',
          )),
        ));
        await _reload();
      }
      return;
    }
    if (!mounted || !widget.session.isCurrent) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        content: Text(context.tr(
          pl: 'Następny spool: wymiary z rysunku skopiowane, pomiary wpisz '
              'od nowa.',
          en: 'Next spool: drawing dimensions copied, enter the measurements '
              'again.',
        )),
      ));
    await _open(copy);
  }

  Future<void> _delete(SpoolCheck check) async {
    if (!widget.session.isCurrent) return;
    final en = context.language == AppLanguage.en;
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => LocalRecordScope(
          originSession: widget.session,
          restartOnAccountChange: false,
          builder: (dialogCtx, __) => AlertDialog(
                title: Text(context.tr(
                    pl: 'Usunąć protokół?', en: 'Delete this record?')),
                content: Text(spoolCheckTitle(check, en: en)),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(dialogCtx, false),
                    child: Text(context.tr(pl: 'Anuluj', en: 'Cancel')),
                  ),
                  FilledButton(
                    key: const ValueKey('sc-delete-confirm'),
                    style: FilledButton.styleFrom(
                        backgroundColor: kFail, foregroundColor: Colors.white),
                    onPressed: () => Navigator.pop(dialogCtx, true),
                    child: Text(context.tr(pl: 'Usuń', en: 'Delete')),
                  ),
                ],
              )),
    );
    if (ok != true || !mounted || !widget.session.isCurrent) return;
    try {
      await widget.store.delete(check.id);
    } on SpoolCheckStoreUnavailable {
      _showUnavailable();
      return;
    } catch (e) {
      debugPrint('[spool_check] delete failed: $e');
      if (mounted && widget.session.isCurrent) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          key: const ValueKey('sc-delete-failed'),
          content: Text(context.tr(
            pl: 'Nie udało się usunąć protokołu — sprawdź historię.',
            en: 'Could not delete the record — check the history.',
          )),
        ));
        await _reload();
      }
      return;
    }
    await _reload();
    if (!mounted || !widget.session.isCurrent) return;
    // Cofnięcie idzie przez magazyn — działa także po zamknięciu ekranu
    // i przy pełnej historii (to odwołanie usunięcia, nie nowy wpis).
    final store = widget.store;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        key: const ValueKey('sc-deleted'),
        content:
            Text(context.tr(pl: 'Protokół usunięty.', en: 'Record deleted.')),
        action: SnackBarAction(
          label: context.tr(pl: 'Cofnij', en: 'Undo'),
          onPressed: () async {
            if (!widget.session.isCurrent) return;
            try {
              await store.restore(check);
            } catch (e) {
              debugPrint('[spool_check] undo failed: $e');
              if (mounted && widget.session.isCurrent) _showUnavailable();
              return;
            }
            if (mounted && widget.session.isCurrent) await _reload();
          },
        ),
      ));
  }

  @override
  Widget build(BuildContext context) {
    final en = context.language == AppLanguage.en;
    final items = _items;
    final visible = _filtered(items ?? const []);
    final filtered = _review || _search.text.trim().isNotEmpty;
    final count = filtered && !_loadFailed
        ? '${visible.length}/${items?.length ?? 0}'
        : '${items?.length ?? 0}';
    return Scaffold(
      appBar: workshopAppBar(
        context,
        title:
            Text(context.tr(pl: 'Tolerancje spoola', en: 'Spool tolerances')),
      ),
      body: WorkspaceBody(
          child: ListView(
        key: const ValueKey('sc-list'),
        padding: EdgeInsets.fromLTRB(
            12, 12, 12, 24 + MediaQuery.viewPaddingOf(context).bottom),
        children: [
          if (items != null && items.length >= SpoolCheckStore.warnAt)
            QuoteNotice(
              adaptToDark: true,
              key: const ValueKey('sc-store-warn'),
              color: context.spoolColor(
                  items.length >= SpoolCheckStore.maxEntries ? kFail : kWarn),
              icon: Icons.inventory_2_outlined,
              text: context.tr(
                pl: 'Historia: ${items.length}/${SpoolCheckStore.maxEntries} '
                    'protokołów. Przy pełnej nowego protokołu nie da się '
                    'zapisać — udostępnij i usuń stare.',
                en: 'History: ${items.length}/${SpoolCheckStore.maxEntries} '
                    'records. When full, a new record cannot be saved — share '
                    'and delete old ones.',
              ),
            ),
          if (_damage?.backupFailed ?? false)
            QuoteNotice(
              adaptToDark: true,
              key: const ValueKey('sc-store-unavailable-banner'),
              color: context.spoolColor(kFail),
              icon: Icons.sd_card_alert_outlined,
              text: spoolStoreUnavailableText(context),
            ),
          if (_damage != null)
            QuoteNotice(
              adaptToDark: true,
              key: const ValueKey('sc-load-damaged'),
              color: context.spoolColor(kFail),
              icon: Icons.report_gmailerrorred_outlined,
              text: _damage!.unreadable
                  ? context.tr(
                      pl: 'Zapisanej historii nie da się odczytać — kopia '
                          'surowego zapisu została w telefonie.',
                      en: 'The saved history could not be read — a raw copy '
                          'is kept on the phone.')
                  : context.tr(
                      pl: 'Część zapisu była nieczytelna: pominięto '
                          '${_damage!.droppedChecks} protokołów, uszkodzeń '
                          'w protokołach: ${_damage!.damagedEntries}. Kopia '
                          'surowego zapisu została w telefonie.',
                      en: 'Part of the saved data was unreadable: '
                          '${_damage!.droppedChecks} record(s) skipped, '
                          '${_damage!.damagedEntries} damaged entr(ies) in '
                          'records. A raw copy is kept on the phone.'),
            ),
          QuoteSection(
            adaptToDark: true,
            title: context.tr(pl: 'Nowy spool', en: 'New spool'),
            subtitle: items != null && items.isNotEmpty
                ? null
                : context.tr(
                    pl: 'Porównaj pomiary z rysunkiem według PFI ES-3, EN 13480-4 lub tolerancji projektu.',
                    en: 'Compare measurements with the drawing using PFI ES-3, EN 13480-4 or project tolerances.',
                  ),
            children: [
              FilledButton.icon(
                key: const ValueKey('sc-new'),
                style: FilledButton.styleFrom(
                    minimumSize: const Size(0, kMinTapTarget)),
                onPressed: items == null || _loadFailed ? null : _new,
                icon: const Icon(Icons.add),
                label: Text(context.tr(pl: 'Nowy protokół', en: 'New record')),
              ),
              if (visible.isNotEmpty) ...[
                const SizedBox(height: 10),
                OutlinedButton.icon(
                  key: const ValueKey('sc-dup-last'),
                  style: OutlinedButton.styleFrom(
                      minimumSize: const Size(0, kMinTapTarget)),
                  onPressed: () => _duplicate(visible.first),
                  icon: const Icon(Icons.copy_all_outlined),
                  label: Text(
                    context.tr(
                      pl: 'Kopiuj wymiary z '
                          '${spoolCheckTitle(visible.first, en: false)}',
                      en: 'Copy dimensions from '
                          '${spoolCheckTitle(visible.first, en: true)}',
                    ),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ],
          ),
          QuoteSection(
            adaptToDark: true,
            title: context.tr(pl: 'Historia ($count)', en: 'History ($count)'),
            children: [
              if (items == null)
                const Padding(
                  padding: EdgeInsets.all(12),
                  child: Center(child: CircularProgressIndicator()),
                )
              else if (items.isEmpty) ...[
                Text(
                  _loadFailed
                      ? context.tr(
                          pl: 'Nie udało się wczytać historii.',
                          en: 'Could not load the history.')
                      : context.tr(
                          pl: 'Brak zapisanych protokołów.',
                          en: 'No saved records yet.'),
                  key: const ValueKey('sc-empty'),
                  style: TextStyle(
                      color: context.spoolColor(kTextSec), fontSize: 13.5),
                ),
                if (_loadFailed)
                  TextButton.icon(
                    key: const ValueKey('sc-retry'),
                    onPressed: () {
                      setState(() => _items = null);
                      unawaited(_reload());
                    },
                    icon: const Icon(Icons.refresh),
                    label: Text(
                        context.tr(pl: 'Spróbuj ponownie', en: 'Try again')),
                  ),
              ] else ...[
                TextField(
                  key: const ValueKey('sc-search'),
                  controller: _search,
                  textInputAction: TextInputAction.search,
                  onChanged: (_) => setState(() {}),
                  decoration: InputDecoration(
                    prefixIcon: const Icon(Icons.search),
                    hintText: MediaQuery.textScalerOf(context).scale(14) > 17 &&
                            MediaQuery.sizeOf(context).width < 400
                        ? 'Spool, ISO, DN'
                        : context.tr(
                            pl: 'Spool, ISO, rysunek, DN',
                            en: 'Spool, ISO, drawing, DN'),
                    suffixIcon: _search.text.isEmpty
                        ? null
                        : IconButton(
                            key: const ValueKey('sc-clear'),
                            tooltip: context.tr(pl: 'Wyczyść', en: 'Clear'),
                            onPressed: () => setState(_search.clear),
                            icon: const Icon(Icons.close),
                          ),
                  ),
                ),
                const SizedBox(height: 8),
                Align(
                  alignment: Alignment.centerLeft,
                  child: FilterChip(
                    key: const ValueKey('sc-review'),
                    label: Text(
                        context.tr(pl: 'Do sprawdzenia', en: 'Needs review')),
                    selected: _review,
                    onSelected: (on) => setState(() => _review = on),
                  ),
                ),
                if (visible.isEmpty) ...[
                  Text(context.tr(
                      pl: 'Brak pasujących protokołów.',
                      en: 'No matching records.')),
                  TextButton(
                    onPressed: () => setState(_clearFilters),
                    child:
                        Text(context.tr(pl: 'Pokaż wszystkie', en: 'Show all')),
                  ),
                ],
              ],
            ],
          ),
          for (final (i, c) in visible.indexed)
            _HistoryTile(
              key: ValueKey('sc-hist-$i'),
              index: i,
              check: c,
              en: en,
              onOpen: () => _open(c),
              onAction: (a) => switch (a) {
                _ItemAction.duplicate => _duplicate(c),
                _ItemAction.delete => _delete(c),
              },
            ),
          QuoteNotice(
            adaptToDark: true,
            icon: Icons.gavel_outlined,
            text: spoolCheckDisclaimer(en: en),
          ),
        ],
      )),
    );
  }
}

class _HistoryTile extends StatelessWidget {
  const _HistoryTile({
    super.key,
    required this.index,
    required this.check,
    required this.en,
    required this.onOpen,
    required this.onAction,
  });

  final int index;
  final SpoolCheck check;
  final bool en;
  final VoidCallback onOpen;
  final Future<void> Function(_ItemAction a) onAction;

  @override
  Widget build(BuildContext context) {
    final r = check.evaluate();
    final o = r.overall;
    final color = context.spoolColor(spoolOverallColor(o));
    final sub = [
      check.date,
      if (check.isoNo.trim().isNotEmpty && check.spoolNo.trim().isNotEmpty)
        check.isoNo.trim(),
      if (check.drawingNo.trim().isNotEmpty) check.drawingNo.trim(),
      if (check.revision.trim().isNotEmpty) check.revision.trim(),
      if (check.dn != null) 'DN${check.dn}',
      check.toleranceSet?.label(en: en) ?? '—',
      '${r.items.length}\u00a0${en ? r.items.length == 1 ? 'item' : 'items' : 'poz.'}',
    ].join(' · ');
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: context.spoolColor(kCard),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(10),
          side: BorderSide(color: context.spoolColor(kBorder)),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          key: ValueKey('sc-open-$index'),
          onTap: onOpen,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 64),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 0, 8),
              child: Row(
                children: [
                  Icon(spoolOverallIcon(o), color: color, size: 26),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(spoolCheckTitle(check, en: en),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                                color: context.spoolColor(kText),
                                fontSize: 15,
                                fontWeight: FontWeight.w700)),
                        const SizedBox(height: 2),
                        Text(sub,
                            style: TextStyle(
                                color: context.spoolColor(kTextSec),
                                fontSize: 12.5)),
                        const SizedBox(height: 2),
                        Text(spoolOverallShort(o, en: en),
                            key: ValueKey('sc-hist-status-$index'),
                            style: TextStyle(
                                color: color,
                                fontSize: 12.5,
                                fontWeight: FontWeight.w800)),
                      ],
                    ),
                  ),
                  PopupMenuButton<_ItemAction>(
                    key: ValueKey('sc-menu-$index'),
                    tooltip: en ? 'More' : 'Więcej',
                    icon: Icon(Icons.more_vert,
                        color: context.spoolColor(kTextSec)),
                    onSelected: onAction,
                    itemBuilder: (_) => [
                      PopupMenuItem(
                        key: const ValueKey('sc-menu-dup'),
                        value: _ItemAction.duplicate,
                        child: Text(en
                            ? 'Next spool in the series (copy)'
                            : 'Następny spool z serii (kopia)'),
                      ),
                      PopupMenuItem(
                        key: const ValueKey('sc-menu-del'),
                        value: _ItemAction.delete,
                        child: Text(en ? 'Delete' : 'Usuń'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
