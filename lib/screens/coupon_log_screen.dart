import '../widgets/workshop_app_bar.dart';
import 'package:flutter/material.dart';
import '../widgets/empty_state.dart';
import 'package:uuid/uuid.dart';

import '../data/heat_tint.dart';
import '../database/coupon_dao.dart';
import '../domain/weld_journal/coupon_entry.dart';
import '../domain/weld_journal/weld_dates.dart';
import '../domain/weld_journal/weld_history.dart' show formatHistoryTime;
import '../i18n/app_language.dart';
import '../services/coupon_log_export.dart';
import '../services/welder_identity.dart';
import '../theme/app_theme.dart';
import '../utils/haptic.dart';
import '../utils/search_text.dart';
import '../widgets/weld_journal/coupon_editor_sheet.dart';
import '../widgets/local_record_scope.dart';
import '../widgets/account_session_popup.dart';
import '../widgets/workspace_body.dart';

// The model and DAO moved to lib/domain/weld_journal/coupon_entry.dart and
// lib/database/coupon_dao.dart; kept importable from here.
export '../database/coupon_dao.dart' show CouponDao;
export '../domain/weld_journal/coupon_entry.dart';

/// A test coupon ("kupon próbny") is a sacrificial weld a welder makes — on
/// food & pharma work, usually at the start of every shift and on every
/// machine — and gets accepted before touching production. This screen is
/// that daily log, which an auditor will ask for: now editable, exportable
/// (CSV/PDF), and carrying the weld program, the O₂ reading and the heat
/// tint level (AWS D18.2). The weld journal links welds to these coupons.
///
/// v25: every change is logged (history per coupon), deleting is soft and
/// reversible ("Pokaż usunięte" → Przywróć), a new coupon starts "to be
/// assessed" instead of OK, and deleting a coupon that welds refer to says
/// which welds will show it as deleted.
/// v33: log należy do konta — po zmianie konta lista startuje od nowa.
class CouponLogScreen extends StatelessWidget {
  const CouponLogScreen({super.key});

  @override
  Widget build(BuildContext context) =>
      LocalRecordScope(builder: (_, session) => _CouponLog(session));
}

class _CouponLog extends StatefulWidget {
  final LocalRecordSession session;
  const _CouponLog(this.session);

  @override
  State<_CouponLog> createState() => _CouponLogScreenState();
}

class _CouponLogScreenState extends State<_CouponLog> {
  static const _uuid = Uuid();
  late final _dao = CouponDao(captureOwner: widget.session.captureOwner);
  bool _current() => mounted && widget.session.isCurrent;
  final _query = TextEditingController();
  String _result = '';
  bool get _filtering => _result.isNotEmpty || _query.text.trim().isNotEmpty;

  void _resetFilters() {
    FocusScope.of(context).unfocus();
    _query.clear();
    setState(() => _result = '');
  }

  static final _separators = RegExp(r'[\s_./–—-]+');
  static String _key(String s) {
    final raw = s.toLowerCase().replaceAll(_separators, '');
    // Preserve non-Latin identifiers while accepting Polish names without accents.
    return RegExp(r'^[a-z0-9ąćęłńóśźż]+$').hasMatch(raw)
        ? foldSearchText(raw)
        : raw;
  }

  List<CouponEntry> get _visible {
    if (!_filtering) return _items;
    final terms = _query.text
        .trim()
        .split(RegExp(r'\s+'))
        .map(_key)
        .where((v) => v.isNotEmpty)
        .toList();
    return _items.where((c) {
      if (_result.isNotEmpty && c.result != _result) return false;
      if (terms.isEmpty) return _query.text.trim().isEmpty;
      final fields = [
        c.welder,
        c.machine,
        c.size,
        c.date,
        c.date.split('-').reversed.join(),
        c.programNo,
        if (c.programNo.isNotEmpty) 'P${c.programNo}',
        c.acceptedBy,
        c.notes,
      ].map(_key).toList();
      return terms.every((term) => fields.any((v) => v.contains(term)));
    }).toList();
  }

  List<CouponEntry> _items = [];
  int _loadVersion = 0;
  bool _loading = true;
  bool _loadFailed = false;
  bool _exporting = false;
  bool _showDeleted = false;

  String get _stamp => WelderIdentityService.instance.current?.stamp ?? '';

  String _tr(String pl, String en) => context.tr(pl: pl, en: en);

  @override
  void initState() {
    super.initState();
    CouponDao.changes.addListener(_load);
    _load();
  }

  @override
  void dispose() {
    CouponDao.changes.removeListener(_load);
    _query.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    if (!mounted || !widget.session.isCurrent) return;
    final version = ++_loadVersion;
    setState(() => _loading = true);
    try {
      await WelderIdentityService.instance.get();
      final all = await _dao.listAll(includeDeleted: _showDeleted);
      if (!_current() || version != _loadVersion) return;
      setState(() {
        _items = all;
        _loadFailed = false;
        _loading = false;
      });
    } catch (e) {
      debugPrint('CouponLog load error: $e');
      if (!_current() || version != _loadVersion) return;
      setState(() {
        _loadFailed = true;
        _loading = false;
      });
    }
  }

  Future<void> _add() async {
    final identity = await WelderIdentityService.instance.get();
    if (!mounted || !widget.session.isCurrent) return;
    final saved = await showCouponEditor(
      context,
      isNew: true,
      dao: _dao,
      initial: CouponEntry(
        id: _uuid.v4(),
        date: isoDate(DateTime.now()),
        welder: identity?.stamp ?? '',
        machine: '',
        size: '',
        // Do oceny — kupon przyjmuje się świadomie, nie domyślnie.
        result: CouponResult.pending,
        notes: '',
      ),
    );
    if (saved != null && _current()) {
      if (_filtering) _resetFilters();
      await Haptic.saved();
      await _load();
    }
  }

  Future<void> _edit(CouponEntry e) async {
    if (!_current() || e.isDeleted) return;
    final saved =
        await showCouponEditor(context, isNew: false, dao: _dao, initial: e);
    if (saved != null && _current()) {
      await Haptic.saved();
      await _load();
    }
  }

  Future<void> _delete(CouponEntry e) async {
    var linked = const <(String, String)>[];
    try {
      linked = await _dao.linkedWelds(e.id);
    } catch (err) {
      debugPrint('CouponLog linked welds error: $err');
    }
    if (!mounted || !widget.session.isCurrent) return;
    final ok = await showOwnerBoundDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        title: Text(ctx.tr(pl: 'Usunąć kupon?', en: 'Delete coupon?')),
        content: Text([
          ctx.tr(
            pl: 'Kupon zniknie z listy, ale zostanie w logu z historią — '
                'przywrócisz go przełącznikiem „Pokaż usunięte”.',
            en: 'The coupon leaves the list but stays in the log with its '
                'history — restore it with "Show deleted".',
          ),
          if (linked.isNotEmpty)
            ctx.tr(
              pl: 'Spoiny powiązane z kuponem (${linked.length}) pokażą go '
                  'jako usunięty: ${linked.map((w) => w.$2).join(', ')}.',
              en: 'Welds linked to it (${linked.length}) will show it as '
                  'deleted: ${linked.map((w) => w.$2).join(', ')}.',
            ),
        ].join('\n\n')),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(ctx.tr(pl: 'Anuluj', en: 'Cancel')),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
                backgroundColor: kFail, foregroundColor: Colors.white),
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(ctx.tr(pl: 'Usuń', en: 'Delete')),
          ),
        ],
      ),
    );
    if (ok != true || !_current()) return;
    try {
      await _dao.softDelete(e.id, by: _stamp);
    } catch (err) {
      debugPrint('CouponLog delete error: $err');
      if (!mounted || !widget.session.isCurrent) return;
      // Fire-and-forget: awaiting the haptic opens an async gap and the
      // BuildContext below would no longer be provably mounted.
      Haptic.error();
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(
            _tr('Nie udało się usunąć kuponu.', 'Failed to delete coupon.')),
      ));
      return;
    }
    if (!mounted || !widget.session.isCurrent) return;
    await Haptic.saved();
    await _load();
    if (!mounted || !widget.session.isCurrent) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(_tr('Usunięto kupon.', 'Coupon deleted.')),
      action: SnackBarAction(
        label: _tr('Cofnij', 'Undo'),
        onPressed: () => _restore(e, quiet: true),
      ),
    ));
  }

  Future<void> _restore(CouponEntry e, {bool quiet = false}) async {
    if (!mounted || !widget.session.isCurrent) return;
    try {
      await _dao.restore(e.id, by: _stamp);
    } catch (err) {
      debugPrint('CouponLog restore error: $err');
      if (!mounted || !widget.session.isCurrent) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(_tr('Nie udało się przywrócić kuponu.',
            'Could not restore the coupon.')),
      ));
      return;
    }
    await _load();
    if (quiet || !mounted || !widget.session.isCurrent) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(_tr('Przywrócono kupon.', 'Coupon restored.')),
    ));
  }

  Future<void> _history(CouponEntry e) async {
    List<CouponHistoryEntry> h;
    try {
      h = await _dao.history(e.id);
    } catch (err) {
      debugPrint('CouponLog history error: $err');
      if (!mounted || !widget.session.isCurrent) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(_tr('Nie udało się odczytać historii kuponu.',
            'Could not read the coupon history.')),
      ));
      return;
    }
    if (!mounted || !widget.session.isCurrent) return;
    final en = AppLanguageController.isEnglish;
    String action(String a) => switch (a) {
          CouponHistoryAction.create => en ? 'Created' : 'Utworzono',
          CouponHistoryAction.update => en ? 'Edited' : 'Edycja',
          CouponHistoryAction.delete => en ? 'Deleted' : 'Usunięto',
          CouponHistoryAction.restore => en ? 'Restored' : 'Przywrócono',
          _ => a,
        };
    await showOwnerBoundBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: kCard,
      builder: (ctx) => SafeArea(
        child: ConstrainedBox(
          constraints:
              BoxConstraints(maxHeight: MediaQuery.sizeOf(ctx).height * 0.7),
          child: ListView(
            shrinkWrap: true,
            padding: const EdgeInsets.all(16),
            children: [
              Text(
                ctx.tr(pl: 'Historia kuponu', en: 'Coupon history'),
                style: const TextStyle(
                    color: kArc, fontSize: 15, fontWeight: FontWeight.w800),
              ),
              const SizedBox(height: 8),
              if (h.isEmpty)
                Text(ctx.tr(pl: 'Brak wpisów.', en: 'No entries.'),
                    style: const TextStyle(color: kTextMut)),
              for (final x in h)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Text(
                    [
                      '${formatHistoryTime(x.at)} · ${action(x.action)}'
                          '${x.byStamp.isEmpty ? '' : ' · ${x.byStamp}'}',
                      if (x.field.isNotEmpty)
                        '${couponFieldLabel(x.field, en: en)}: '
                            '${x.oldValue.isEmpty ? '—' : x.oldValue} -> '
                            '${x.newValue.isEmpty ? '—' : x.newValue}'
                      else if ((x.newValue.isNotEmpty ? x.newValue : x.oldValue)
                          .isNotEmpty)
                        x.newValue.isNotEmpty ? x.newValue : x.oldValue,
                    ].join('\n'),
                    style: const TextStyle(fontSize: 13, color: kText),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _export({required bool pdf}) async {
    if (!_current() || _exporting || _loadFailed || _loading) return;
    // Keep the exact selection from the tap. Deleted rows are for history.
    final selected = _visible.where((c) => !c.isDeleted).toList();
    if (selected.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(
            _tr('Brak kuponów do wyeksportowania.', 'No coupons to export.')),
      ));
      return;
    }
    setState(() => _exporting = true);
    try {
      if (pdf) {
        await CouponLogExport.sharePdf(selected, mayShare: _current);
      } else {
        await CouponLogExport.shareCsv(selected, mayShare: _current);
      }
    } catch (e) {
      debugPrint('CouponLog export error: $e');
      if (mounted && widget.session.isCurrent) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(_tr('Nie udało się wyeksportować logu.',
              'Failed to export the log.')),
        ));
      }
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final visible = _visible;
    final count = visible.where((c) => !c.isDeleted).length;
    return Scaffold(
      appBar: workshopAppBar(
        context,
        title: Text(_tr('Log kuponów próbnych', 'Test coupon log')),
        actions: [
          IconButton(
            icon: const Icon(Icons.table_view_outlined),
            tooltip: _tr('Eksport CSV (Excel)', 'Export CSV (Excel)'),
            onPressed: _exporting || _loadFailed || _loading
                ? null
                : () => _export(pdf: false),
          ),
          IconButton(
            icon: const Icon(Icons.picture_as_pdf_outlined),
            tooltip: _tr('Eksport PDF', 'Export PDF'),
            onPressed: _exporting || _loadFailed || _loading
                ? null
                : () => _export(pdf: true),
          ),
          PopupMenuButton<String>(
            tooltip: _tr('Więcej', 'More'),
            onSelected: (_) {
              setState(() => _showDeleted = !_showDeleted);
              _load();
            },
            itemBuilder: (_) => [
              CheckedPopupMenuItem(
                value: 'deleted',
                checked: _showDeleted,
                child: Text(_tr('Pokaż usunięte', 'Show deleted')),
              ),
            ],
          ),
        ],
      ),
      body: WorkspaceBody(
          child: _loading
              ? const Center(child: CircularProgressIndicator(color: kArc))
              : _loadFailed
                  ? Center(
                      child: SingleChildScrollView(
                          child: EmptyState(
                      icon: Icons.storage_outlined,
                      title: context.tr(
                          pl: 'Nie udało się wczytać logu kuponów',
                          en: 'Could not load the coupon log'),
                      actionLabel:
                          context.tr(pl: 'Ponów odczyt', en: 'Retry loading'),
                      onAction: _load,
                    )))
                  : _items.isEmpty
                      ? Center(
                          child: SingleChildScrollView(
                            child: EmptyState(
                              icon: Icons.science_outlined,
                              title: _tr('Brak kuponów', 'No test coupons yet'),
                              subtitle: _tr(
                                'Dodaj pierwszy kupon próbny przyciskiem „Kupon”.',
                                'Use Coupon to record your first test coupon.',
                              ),
                            ),
                          ),
                        )
                      : ListView.builder(
                          keyboardDismissBehavior:
                              ScrollViewKeyboardDismissBehavior.onDrag,
                          padding: const EdgeInsets.fromLTRB(14, 12, 14, 16),
                          itemCount: visible.isEmpty ? 2 : visible.length + 1,
                          itemBuilder: (_, i) {
                            if (i == 0) return _filters(count);
                            if (visible.isEmpty) {
                              return EmptyState(
                                icon: Icons.search_off_outlined,
                                title: _tr('Brak pasujących kuponów',
                                    'No matching coupons'),
                                actionLabel:
                                    _tr('Wyczyść filtry', 'Clear filters'),
                                actionIcon: Icons.filter_alt_off_outlined,
                                onAction: _resetFilters,
                              );
                            }
                            final entry = visible[i - 1];
                            return _CouponTile(
                              entry: entry,
                              onTap: () => entry.isDeleted
                                  ? _history(entry)
                                  : _edit(entry),
                              onAction: (a) => switch (a) {
                                'history' => _history(entry),
                                'restore' => _restore(entry),
                                _ => _delete(entry),
                              },
                            );
                          },
                        )),
      bottomNavigationBar: MediaQuery.viewInsetsOf(context).bottom > 0
          ? null
          : SafeArea(
              top: false,
              minimum: const EdgeInsets.symmetric(vertical: 8, horizontal: 12),
              child:
                  Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                FloatingActionButton.extended(
                  onPressed: _loading || _loadFailed ? null : _add,
                  icon: const Icon(Icons.add),
                  label: Text(_tr('Kupon', 'Coupon')),
                  elevation: 0,
                  backgroundColor: kArc,
                  foregroundColor: kOnArc,
                ),
              ]),
            ),
    );
  }

  Widget _filters(int count) {
    final labels = {
      '': _tr('Wszystkie', 'All'),
      CouponResult.pending: _tr('Do oceny', 'To assess'),
      CouponResult.ok: 'OK',
      CouponResult.nok: 'NOK',
    };
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Expanded(
              child: TextField(
            key: const ValueKey('coupon-search'),
            controller: _query,
            textInputAction: TextInputAction.search,
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(
              labelText: _tr('Szukaj kuponu', 'Find a coupon'),
              hintText:
                  _tr('Maszyna, stempel, program', 'Machine, stamp, program'),
              prefixIcon: const Icon(Icons.search),
              suffixIcon: _query.text.isEmpty
                  ? null
                  : IconButton(
                      icon: const Icon(Icons.clear),
                      tooltip: _tr('Wyczyść wyszukiwanie', 'Clear search'),
                      onPressed: () => setState(_query.clear),
                    ),
            ),
          )),
          const SizedBox(width: 6),
          PopupMenuButton<String>(
            tooltip: _tr('Filtr wyniku', 'Filter by result'),
            icon: Icon(_result.isEmpty ? Icons.filter_list : Icons.filter_alt,
                color: kArc),
            onSelected: (value) => setState(() => _result = value),
            itemBuilder: (_) => [
              for (final entry in labels.entries)
                CheckedPopupMenuItem(
                  value: entry.key,
                  checked: _result == entry.key,
                  child: Text(entry.value),
                ),
            ],
          ),
        ]),
        if (_filtering || _showDeleted)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Wrap(
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 8,
                children: [
                  if (_result.isNotEmpty)
                    InputChip(
                      label: Text(labels[_result]!),
                      onDeleted: () => setState(() => _result = ''),
                      deleteButtonTooltipMessage:
                          _tr('Usuń filtr wyniku', 'Clear result filter'),
                    ),
                  Text(_tr('Do eksportu: $count', 'For export: $count'),
                      style: Theme.of(context).textTheme.labelLarge),
                ]),
          ),
      ]),
    );
  }
}

class _CouponTile extends StatelessWidget {
  final CouponEntry entry;
  final VoidCallback onTap;
  final ValueChanged<String> onAction;
  const _CouponTile(
      {required this.entry, required this.onTap, required this.onAction});

  @override
  Widget build(BuildContext context) {
    final c = entry.isDeleted
        ? kTextMut
        : entry.isOk
            ? kPass
            : entry.isRejected
                ? kFail
                : kArc;
    final resultLabel = entry.isPending
        ? context.tr(pl: 'do oceny', en: 'to assess')
        : entry.result;
    final tint =
        kHeatTintLevels.where((l) => l.level == entry.heatTint).firstOrNull;
    final oxygen = formatO2Ppm(entry.o2Ppm);
    final details = [
      if (entry.programNo.isNotEmpty) 'P${entry.programNo}',
      if (entry.o2Ppm != null)
        context.tr(
            pl: 'O2 ${oxygen.replaceAll('.', ',')} ppm', en: 'O2 $oxygen ppm'),
      if (tint != null)
        '${context.tr(pl: 'Przebarwienie', en: 'Tint')} ${tint.level}',
    ];
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: Container(
          padding: const EdgeInsets.fromLTRB(12, 2, 0, 12),
          decoration: BoxDecoration(
            color: kCard,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: kBorder),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(children: [
                Expanded(
                    child: Wrap(
                  spacing: 10,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 8, vertical: 5),
                      decoration: BoxDecoration(
                        color: c.withValues(alpha: 0.14),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: c.withValues(alpha: 0.4)),
                      ),
                      child: Text(resultLabel,
                          style: TextStyle(
                              color: c,
                              fontSize: 12,
                              fontWeight: FontWeight.w800)),
                    ),
                    if (tint != null) ...[
                      Container(
                        width: 18,
                        height: 18,
                        decoration: BoxDecoration(
                          color: tint.swatch,
                          borderRadius: BorderRadius.circular(4),
                          border: Border.all(color: kBorder),
                        ),
                      ),
                    ],
                    if (entry.date.isNotEmpty)
                      Text(entry.date,
                          style:
                              const TextStyle(color: kTextSec, fontSize: 12)),
                  ],
                )),
                PopupMenuButton<String>(
                  tooltip: context.tr(pl: 'Akcje kuponu', en: 'Coupon actions'),
                  icon: const Icon(Icons.more_vert, color: kTextSec),
                  onSelected: onAction,
                  itemBuilder: (_) => [
                    PopupMenuItem(
                        value: 'history',
                        child: Text(context.tr(
                            pl: 'Historia zmian', en: 'Change history'))),
                    if (entry.isDeleted)
                      PopupMenuItem(
                          value: 'restore',
                          child:
                              Text(context.tr(pl: 'Przywróć', en: 'Restore')))
                    else
                      PopupMenuItem(
                          value: 'delete',
                          child: Text(context.tr(pl: 'Usuń…', en: 'Delete…'),
                              style: const TextStyle(color: kFail))),
                  ],
                ),
              ]),
              Padding(
                padding: const EdgeInsets.only(right: 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      [
                        if (entry.welder.isNotEmpty) entry.welder,
                        if (entry.machine.isNotEmpty) entry.machine,
                        if (entry.size.isNotEmpty) entry.size,
                      ].join('  ·  '),
                      style: TextStyle(
                          color: kText,
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                          decoration: entry.isDeleted
                              ? TextDecoration.lineThrough
                              : null),
                    ),
                    if (entry.isDeleted)
                      Text(context.tr(pl: 'usunięty', en: 'deleted'),
                          style: const TextStyle(color: kFail, fontSize: 12)),
                    if (entry.acceptedBy.isNotEmpty)
                      Text(
                          '${context.tr(pl: 'przyjął', en: 'accepted by')} '
                          '${entry.acceptedBy}'
                          '${entry.acceptedAt.isEmpty ? '' : ' · ${entry.acceptedAt}'}',
                          style:
                              const TextStyle(color: kTextSec, fontSize: 12)),
                    if (details.isNotEmpty)
                      Wrap(spacing: 12, children: [
                        for (final detail in details)
                          Text(detail,
                              style: const TextStyle(color: kTextSec, fontSize: 12)),
                      ]),
                    if (entry.notes.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 3),
                        child: Text(entry.notes,
                            style:
                                const TextStyle(color: kTextSec, fontSize: 12),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
