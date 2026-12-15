// Rejestr przyrządów i kalibracji: po terminie na górze, „skalibrowane
// dziś” jednym dotknięciem, eksport CSV/PDF, przypomnienia 30 i 7 dni przed
// terminem.

import '../../widgets/workshop_app_bar.dart';
import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';

import '../../widgets/empty_state.dart';
import '../../database/instrument_dao.dart';
import '../../domain/instruments/instrument.dart';
import '../../domain/qualification/qualification_dates.dart';
import '../../i18n/app_language.dart';
import '../../services/instrument_export.dart';
import '../../theme/app_theme.dart';
import '../../utils/haptic.dart';
import '../../utils/search_text.dart';
import 'instrument_edit_page.dart';
import '../../widgets/local_record_scope.dart';
import '../../widgets/workspace_body.dart';

Color _statusColor(BuildContext context, InstrumentStatus s) {
  final colors = Theme.of(context).colorScheme;
  final dark = colors.brightness == Brightness.dark;
  return switch (s) {
    InstrumentStatus.ok => dark ? const Color(0xff91dfb4) : kPass,
    InstrumentStatus.dueSoon => dark ? const Color(0xffffd18b) : kWarn,
    InstrumentStatus.overdue => dark ? colors.error : kFail,
    InstrumentStatus.unknown => colors.onSurfaceVariant,
  };
}

/// v34: rejestr należy do konta — po zmianie konta lista startuje od nowa.
class InstrumentRegisterPage extends StatelessWidget {
  final InstrumentDao? dao;

  /// Do testów — „dziś”.
  final DateTime Function()? clock;

  const InstrumentRegisterPage({super.key, this.dao, this.clock});

  @override
  Widget build(BuildContext context) => LocalRecordScope(
      builder: (_, session) => _InstrumentRegister(
          dao: dao ?? InstrumentDao(captureOwner: session.captureOwner),
          clock: clock));
}

class _InstrumentRegister extends StatefulWidget {
  final InstrumentDao dao;
  final DateTime Function()? clock;

  const _InstrumentRegister({required this.dao, this.clock});

  @override
  State<_InstrumentRegister> createState() => _InstrumentRegisterPageState();
}

class _InstrumentRegisterPageState extends State<_InstrumentRegister> {
  late final InstrumentDao _dao = widget.dao;
  List<Instrument> _all = const [];
  bool _loading = true;
  bool _failed = false;
  final _search = TextEditingController();
  bool _onlyDue = false;

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  void _resetFilters() {
    setState(() {
      _onlyDue = false;
      _search.clear();
    });
  }

  bool _remindersOn = false;
  int _loadId = 0;
  DateTime? _registerDay;
  List<Instrument> _sorted = const [];
  final _status = <Instrument, InstrumentStatus>{};
  final _toCheck = <Instrument>{};
  final _searchable = <Instrument, (String, String)>{};

  void _prepareList(DateTime today) {
    if (_registerDay == today) return;
    _registerDay = today;
    _sorted = sortForRegister(_all, today);
    _status.clear();
    _toCheck.clear();
    for (final item in _sorted) {
      _status[item] = item.statusOn(today);
      if (item.issueOn(today) != null) _toCheck.add(item);
    }
  }

  (String, String) _searchFields(Instrument item) {
    final fields = [
      item.name,
      item.serialNo,
      item.location,
      item.certificateNo,
      item.kind.labelPl,
      item.kind.labelEn
    ];
    return (
      fields.join(' ').toLowerCase(),
      fields.map((s) => foldSearchText(s).replaceAll(' ', '')).join(' ')
    );
  }

  DateTime get _today => dateOnly((widget.clock ?? DateTime.now)());

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    if (!mounted) return;
    final request = ++_loadId;
    if (!_loading) setState(() => _loading = true);
    var failed = false;
    List<Instrument> all = const [];
    var reminders = false;
    try {
      all = await _dao.listAll();
      reminders = await instrumentReminders.isEnabled();
    } catch (_) {
      failed = true;
    }
    if (!mounted || request != _loadId) return;
    setState(() {
      _all = all;
      _registerDay = null;
      _searchable.clear();
      _failed = failed;
      _remindersOn = reminders;
      _loading = false;
    });
  }

  Future<void> _afterChange() async {
    await _load();
    if (!mounted || _failed || _loading) return;
    unawaited(rescheduleInstrumentReminders(_all,
        english: context.language == AppLanguage.en));
  }

  Future<void> _edit([Instrument? i]) async {
    final session = LocalRecordSession.capture();
    final saved = await Navigator.of(context).push<Instrument>(
        MaterialPageRoute(
            builder: (_) => InstrumentEditPage(
                instrument: i,
                clock: widget.clock ?? DateTime.now,
                onSave: _dao.save,
                originSession: session)));
    if (!mounted || saved == null) return;
    await _afterChange();
  }

  Future<void> _calibratedToday(Instrument i) async {
    final calibrated = i.calibratedOn(_today);
    if (!await _writeChange(_dao.save(calibrated))) return;
    Haptic.saved();
    if (!mounted) return;
    final due = calibrated.dueDate;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(context.tr(
          pl: 'Zapisano kalibrację z dziś. Następna: ${due == null ? '—' : formatIsoDate(due)}.',
          en: 'Calibration saved for today. Next: ${due == null ? '—' : formatIsoDate(due)}.')),
    ));
  }

  Future<void> _delete(Instrument i) async {
    if (!await _writeChange(_dao.softDelete(i.id))) return;
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        content: Text(
            context.tr(pl: 'Usunięto przyrząd.', en: 'Instrument removed.')),
        action: SnackBarAction(
          label: context.tr(pl: 'Cofnij', en: 'Undo'),
          onPressed: () async {
            await _writeChange(_dao.restore(i.id));
          },
        ),
      ));
  }

  Future<bool> _writeChange(Future<void> write) async {
    try {
      await write;
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(context.tr(
            pl: 'Nie udało się zapisać zmiany. Spróbuj ponownie.',
            en: 'Could not save the change. Try again.',
          )),
        ));
      }
      return false;
    }
    if (mounted) await _afterChange();
    return true;
  }

  Future<void> _toggleReminders(bool on) async {
    final en = context.language == AppLanguage.en;
    if (on) {
      final ok = await instrumentReminders.enable(
          planInstrumentReminders(_all, now: DateTime.now(), english: en));
      if (!mounted) return;
      setState(() => _remindersOn = ok);
      if (!ok) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(context.tr(
                pl: 'Bez zgody na powiadomienia przypomnienia nie zadziałają.',
                en: 'Reminders need notification permission.'))));
      }
    } else {
      await instrumentReminders.disable();
      if (mounted) setState(() => _remindersOn = false);
    }
  }

  Future<void> _export(
      String kind, List<Instrument> records, LocalRecordSession session) async {
    bool mayShare() => mounted && session.isCurrent;
    if (!mayShare()) return;
    try {
      if (kind.endsWith('csv')) {
        await InstrumentExport.shareCsv(records, mayShare: mayShare);
      } else {
        await InstrumentExport.sharePdf(records, mayShare: mayShare);
      }
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(context.tr(
              pl: 'Nie udało się wyeksportować.', en: 'Export failed.'))));
    }
  }

  @override
  Widget build(BuildContext context) {
    final en = context.language == AppLanguage.en;
    final today = _today;
    _prepareList(today);
    final overdue =
        _status.values.where((s) => s == InstrumentStatus.overdue).length;
    final soon =
        _status.values.where((s) => s == InstrumentStatus.dueSoon).length;
    final query = _search.text.trim().toLowerCase();
    final terms = [
      for (final raw in query.split(RegExp(r'\s+')))
        if (raw.isNotEmpty) (raw, foldSearchText(raw).replaceAll(' ', '')),
    ];
    final visible = _sorted.where((item) {
      final status = _status[item];
      if (_onlyDue &&
          status != InstrumentStatus.overdue &&
          status != InstrumentStatus.dueSoon &&
          !_toCheck.contains(item)) {
        return false;
      }
      if (terms.isEmpty) return true;
      final (plain, folded) =
          _searchable.putIfAbsent(item, () => _searchFields(item));
      return terms.every((term) =>
          plain.contains(term.$1) ||
          (term.$2.isNotEmpty && folded.contains(term.$2)));
    }).toList();
    final filtered = terms.isNotEmpty || _onlyDue;
    final session = LocalRecordSession.capture();
    return Scaffold(
      appBar: workshopAppBar(
        context,
        title: Text(context.tr(
            pl: 'Przyrządy i kalibracja', en: 'Instruments & calibration')),
        actions: [
          PopupMenuButton<String>(
            enabled: !_failed && !_loading && _all.isNotEmpty,
            tooltip: context.tr(pl: 'Eksport', en: 'Export'),
            icon: const Icon(Icons.ios_share),
            onSelected: (kind) => _export(
                kind, kind.startsWith('visible-') ? visible : _sorted, session),
            itemBuilder: (_) => [
              PopupMenuItem(
                  value: 'csv',
                  child: Text(filtered
                      ? context.tr(
                          pl: 'Cały rejestr · CSV', en: 'Full register · CSV')
                      : 'CSV (Excel)')),
              PopupMenuItem(
                  value: 'pdf',
                  child: Text(filtered
                      ? context.tr(
                          pl: 'Cały rejestr · PDF', en: 'Full register · PDF')
                      : context.tr(pl: 'PDF rejestru', en: 'Register PDF'))),
              if (filtered && visible.isNotEmpty)
                for (final ext in ['csv', 'pdf'])
                  PopupMenuItem(
                      value: 'visible-$ext',
                      child: Text(context.tr(
                          pl: 'Widoczne (${visible.length}) · ${ext.toUpperCase()}',
                          en: 'Visible (${visible.length}) · ${ext.toUpperCase()}'))),
            ],
          ),
        ],
      ),
      bottomNavigationBar: MediaQuery.viewInsetsOf(context).bottom > 0
          ? null
          : SafeArea(
              top: false,
              minimum: const EdgeInsets.symmetric(vertical: 8, horizontal: 12),
              child:
                  Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                FloatingActionButton.extended(
                  key: const ValueKey('instrument-add'),
                  backgroundColor: kArc,
                  foregroundColor: kOnArc,
                  elevation: 0,
                  onPressed: _loading || _failed ? null : () => _edit(),
                  icon: const Icon(Icons.add),
                  label: Text(
                      context.tr(pl: 'Dodaj przyrząd', en: 'Add instrument'),
                      style: const TextStyle(fontWeight: FontWeight.w800)),
                ),
              ]),
            ),
      body: WorkspaceBody(
          child: _loading
              ? const Center(child: CircularProgressIndicator(color: kArc))
              : ListView(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
                  keyboardDismissBehavior:
                      ScrollViewKeyboardDismissBehavior.onDrag,
                  children: [
                    if (_failed)
                      EmptyState(
                        icon: Icons.storage_outlined,
                        title: context.tr(
                            pl: 'Nie udało się odczytać rejestru przyrządów',
                            en: 'Could not load the instrument register'),
                        actionLabel:
                            context.tr(pl: 'Ponów odczyt', en: 'Retry loading'),
                        actionIcon: Icons.refresh,
                        onAction: _load,
                      ),
                    if (_all.isNotEmpty) ...[
                      TextField(
                        key: const ValueKey('instrument-search'),
                        controller: _search,
                        textInputAction: TextInputAction.search,
                        onChanged: (_) => setState(() {}),
                        decoration: InputDecoration(
                          labelText: context.tr(
                              pl: 'Szukaj przyrządu', en: 'Find an instrument'),
                          hintText: context.tr(
                              pl: 'Nazwa, numer, świadectwo lub miejsce',
                              en: 'Name, number, certificate or location'),
                          prefixIcon: const Icon(Icons.search),
                          suffixIcon: _search.text.isEmpty
                              ? null
                              : IconButton(
                                  tooltip: context.tr(
                                      pl: 'Wyczyść wyszukiwanie',
                                      en: 'Clear search'),
                                  icon: const Icon(Icons.close),
                                  onPressed: () => setState(_search.clear),
                                ),
                        ),
                      ),
                      const SizedBox(height: 12),
                    ],
                    if (_all.isNotEmpty)
                      Wrap(
                        spacing: 8,
                        runSpacing: 6,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          _Count(
                              color: _statusColor(
                                  context, InstrumentStatus.overdue),
                              value: overdue,
                              label:
                                  context.tr(pl: 'po terminie', en: 'overdue')),
                          _Count(
                              color: _statusColor(
                                  context, InstrumentStatus.dueSoon),
                              value: soon,
                              label:
                                  context.tr(pl: '≤ 30 dni', en: '≤ 30 days')),
                          if (_toCheck.isNotEmpty)
                            _Count(
                                color: Theme.of(context).colorScheme.error,
                                value: _toCheck.length,
                                label: context.tr(
                                    pl: 'do sprawdzenia', en: 'to review')),
                          FilterChip(
                            key: const ValueKey('instrument-only-due'),
                            label: Text(context.tr(
                                pl: 'Tylko pilne', en: 'Urgent only')),
                            selected: _onlyDue,
                            onSelected: (v) => setState(() => _onlyDue = v),
                          ),
                        ],
                      ),
                    if (instrumentReminders.supported && _all.isNotEmpty)
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        value: _remindersOn,
                        onChanged: (v) => unawaited(_toggleReminders(v)),
                        title: Text(context.tr(
                            pl: 'Przypomnienia 30 i 7 dni przed terminem',
                            en: 'Reminders 30 and 7 days before due')),
                      )
                    else if (!kIsWeb &&
                        !instrumentReminders.supported &&
                        _all.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: Text(
                            context.tr(
                                pl:
                                    'Przypomnienia działają na telefonie (Android/iOS).',
                                en:
                                    'Reminders work on the phone (Android/iOS).'),
                            style: TextStyle(
                                fontSize: 12,
                                color: Theme.of(context)
                                    .colorScheme
                                    .onSurfaceVariant)),
                      ),
                    const SizedBox(height: 8),
                    if (_all.isEmpty && !_failed)
                      EmptyState(
                        icon: Icons.straighten_outlined,
                        title: context.tr(
                            pl: 'Brak przyrządów w rejestrze',
                            en: 'No instruments registered'),
                        subtitle: context.tr(
                          pl: 'Dodaj przyrząd i termin jego następnej kalibracji.',
                          en: 'Add an instrument and its next calibration date.',
                        ),
                      )
                    else if (visible.isEmpty && !_failed)
                      EmptyState(
                        icon: query.isEmpty
                            ? Icons.event_available_outlined
                            : Icons.search_off,
                        actionIcon: Icons.filter_alt_off_outlined,
                        title: query.isEmpty
                            ? context.tr(
                                pl: 'Brak pilnych terminów',
                                en: 'No urgent due dates')
                            : context.tr(
                                pl: 'Brak pasujących przyrządów',
                                en: 'No matching instruments'),
                        actionLabel: context.tr(
                            pl: 'Pokaż wszystkie przyrządy',
                            en: 'Show all instruments'),
                        onAction: _resetFilters,
                      ),
                    for (final i in visible)
                      _InstrumentCard(
                        key: ValueKey('instrument-${i.id}'),
                        instrument: i,
                        today: today,
                        en: en,
                        onEdit: () => _edit(i),
                        onCalibrated: () => _calibratedToday(i),
                        onDelete: () => _delete(i),
                      ),
                  ],
                )),
    );
  }
}

class _Count extends StatelessWidget {
  final Color color;
  final int value;
  final String label;
  const _Count({required this.color, required this.value, required this.label});

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: color.withValues(alpha: value > 0 ? 0.15 : 0.05),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Text('$value $label',
            style: TextStyle(
                color: value > 0
                    ? color
                    : Theme.of(context).colorScheme.onSurfaceVariant,
                fontWeight: FontWeight.w800,
                fontSize: 12.5)),
      );
}

class _InstrumentCard extends StatelessWidget {
  final Instrument instrument;
  final DateTime today;
  final bool en;
  final VoidCallback onEdit;
  final VoidCallback onCalibrated;
  final VoidCallback onDelete;

  const _InstrumentCard({
    super.key,
    required this.instrument,
    required this.today,
    required this.en,
    required this.onEdit,
    required this.onCalibrated,
    required this.onDelete,
  });

  @override
  Widget build(BuildContext context) {
    final i = instrument;
    final status = i.statusOn(today);
    final issue = i.issueOn(today);
    final colors = Theme.of(context).colorScheme;
    final color = issue != null ? colors.error : _statusColor(context, status);
    final due = i.dueOn(today);
    final days = i.daysLeft(today) ?? 0;
    final dueText = issue != null
        ? issue.label(english: en)
        : due == null
            ? context.tr(pl: 'brak terminu', en: 'no due date')
            : switch (days) {
                -1 => context.tr(
                    pl: 'termin minął wczoraj (${formatIsoDate(due)})',
                    en: 'due yesterday (${formatIsoDate(due)})'),
                0 => context.tr(
                    pl: 'termin dziś (${formatIsoDate(due)})',
                    en: 'due today (${formatIsoDate(due)})'),
                1 => context.tr(
                    pl: 'termin jutro (${formatIsoDate(due)})',
                    en: 'due tomorrow (${formatIsoDate(due)})'),
                < 0 => context.tr(
                    pl: 'po terminie ${-days} dni (${formatIsoDate(due)})',
                    en: 'overdue by ${-days} days (${formatIsoDate(due)})'),
                _ => context.tr(
                    pl: 'termin ${formatIsoDate(due)} · za $days dni',
                    en: 'due ${formatIsoDate(due)} · in $days days'),
              };
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Material(
        color: colors.brightness == Brightness.dark
            ? colors.surfaceContainerLow
            : kCard,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(
              color: status == InstrumentStatus.overdue || issue != null
                  ? color.withValues(alpha: 0.6)
                  : colors.brightness == Brightness.dark
                      ? colors.outlineVariant
                      : kBorder),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onEdit,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 10, 4, 10),
            child: Row(
              children: [
                Container(
                  width: 10,
                  height: 44,
                  decoration: BoxDecoration(
                      color: color, borderRadius: BorderRadius.circular(4)),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(i.displayName(en: en),
                          style: const TextStyle(
                              fontWeight: FontWeight.w700, fontSize: 15)),
                      Text(
                        [
                          en ? i.kind.labelEn : i.kind.labelPl,
                          if (i.location.trim().isNotEmpty) i.location.trim(),
                        ].join(' · '),
                        style: TextStyle(
                            fontSize: 12.5, color: colors.onSurfaceVariant),
                      ),
                      const SizedBox(height: 2),
                      Text(dueText,
                          style: TextStyle(
                              fontSize: 12.5,
                              color: color,
                              fontWeight: FontWeight.w700)),
                    ],
                  ),
                ),
                PopupMenuButton<String>(
                  tooltip: context.tr(pl: 'Więcej', en: 'More'),
                  onSelected: (v) => switch (v) {
                    'cal' => onCalibrated(),
                    'del' => onDelete(),
                    _ => onEdit(),
                  },
                  itemBuilder: (_) => [
                    if (issue == null &&
                        validCalibrationInterval(i.intervalMonths))
                      PopupMenuItem(
                          value: 'cal',
                          child: Text(context.tr(
                              pl: 'Skalibrowane dziś',
                              en: 'Calibrated today'))),
                    PopupMenuItem(
                        value: 'edit',
                        child: Text(context.tr(pl: 'Edytuj', en: 'Edit'))),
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
