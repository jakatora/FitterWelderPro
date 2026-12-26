// Weld journal (weld log / weld map) — the list screen.
//
// The model, numbering, filter, history, statistics and storage live in
// lib/domain/weld_journal/ and lib/database/weld_journal_dao.dart; the weld
// card and the sheets in lib/widgets/weld_journal/. This file wires them
// together. What changed for the inspector (schema v20):
//   * every change is logged (who — welder stamp, when, field, old → new),
//     deleting is soft and reversible, and the status changes only through
//     an explicit, confirmed choice — the badge no longer cycles on a tap;
//   * NDT per method, repairs R1/R2 keeping the previous result, PWHT,
//     acceptance, and a summary with the B31.3 §341.3.4 counter;
//   * filters by project, line/ISO, welder, dates, status and NDT — and the
//     CSV/PDF export is exactly the visible set;
//   * natural weld-number order, prefix-preserving number suggestion and a
//     duplicate warning; "next weld" and remembered values for gloved hands.
// v25 (quality documentation):
//   * document consistency (status / acceptance vs NDT, dates, PWHT, coupon)
//     is a badge on the list and an explicit warning on a status change;
//   * the coupon link is live — a NOK or deleted coupon shows on the tile;
//   * compliance uses the WPS content in force on the weld date;
//   * the PDF carries the QC remarks ("saved despite warnings") and the
//     change history as an appendix;
//   * a banner asks for the welder stamp when none is set (after a restore).
import '../database/project_dao.dart';
import '../models/project.dart';
import '../models/scan_sheet.dart';
import '../widgets/workshop_app_bar.dart';
import '../widgets/scan_import_notice.dart';
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart' show mapEquals;
import '../widgets/empty_state.dart';
import '../widgets/weld_journal/journal_session_view.dart';
import 'package:uuid/uuid.dart';

import '../database/coupon_dao.dart';
import '../database/weld_journal_dao.dart';
import '../database/wps_dao.dart';
import '../domain/weld_journal/coupon_entry.dart';
import '../domain/weld_journal/weld_consistency.dart';
import '../domain/weld_journal/weld_history.dart';
import '../domain/qualification/certificate_status.dart' show JournalWeld;
import '../domain/weld_journal/weld_compliance.dart';
import '../domain/weld_journal/weld_dates.dart';
import '../domain/weld_journal/weld_defaults.dart';
import '../domain/weld_journal/weld_entry.dart';
import '../domain/weld_journal/weld_filter.dart';
import '../domain/weld_journal/weld_journal_settings.dart';
import '../domain/weld_journal/weld_numbering.dart';
import '../domain/weld_journal/weld_stats.dart';
import '../domain/weld_journal/weld_repair.dart' show WeldRepairTimeline;
import '../features/progress/progress_page.dart';
import '../i18n/app_language.dart';
import '../services/weld_journal_export.dart';
import '../services/welder_identity.dart';
import '../services/welder_qualification_service.dart';
import '../theme/app_theme.dart';
import '../widgets/help_button.dart';
import 'welder_identity_setup_screen.dart';
import '../widgets/weld_journal/weld_compliance_view.dart';
import '../widgets/weld_journal/weld_editor_sheet.dart';
import '../widgets/weld_journal/weld_filter_sheet.dart';
import '../widgets/weld_journal/weld_history_view.dart';
import '../widgets/weld_journal/weld_repair_dialog.dart';
import '../widgets/weld_journal/weld_settings_sheet.dart';
import '../widgets/weld_journal/weld_status_dialog.dart';
import '../widgets/weld_journal/weld_summary_sheet.dart';
import '../widgets/weld_journal/wj_ui.dart';
import '../widgets/workspace_body.dart';

// Kept importable from here: tests and the backup restore reach the journal
// model, filter, DAO and last-project helpers through this screen's library.
export '../database/weld_journal_dao.dart' show WeldJournalDao;
export '../domain/weld_journal/weld_defaults.dart'
    show kLastWeldProjectPrefsKey, loadLastWeldProject, saveLastWeldProject;
export '../domain/weld_journal/weld_entry.dart';
export '../domain/weld_journal/weld_filter.dart';

// Locale-aware decimal separator for stored numeric strings (OD, t).
String _localizedNum(String raw) => AppLanguageController.isEnglish
    ? raw.replaceAll(',', '.')
    : raw.replaceAll('.', ',');

class WeldJournalScreen extends StatelessWidget {
  const WeldJournalScreen({super.key, this.cutProjectId, this.initialFilter = const WeldJournalFilter()});
  final WeldJournalFilter initialFilter;
  final String? cutProjectId;
  @override
  Widget build(BuildContext context) => JournalAccountView(
      builder: (context, session) {
        final page = _JournalScreen(
          key: ValueKey(cutProjectId),
          cutProjectId: cutProjectId,
          session: session,
          initialFilter: initialFilter,
        );
        // Like the weld card, counters and chips use ink on paper.
        return Theme.of(context).brightness == Brightness.dark
            ? Theme(data: buildAppTheme(), child: page)
            : page;
      });
}

class _JournalScreen extends StatefulWidget {
  const _JournalScreen({super.key, this.cutProjectId, required this.session, required this.initialFilter});
  final String? cutProjectId;
  final WeldJournalFilter initialFilter;
  final JournalViewSession session;
  @override
  State<_JournalScreen> createState() => _WeldJournalScreenState();
}

class _WeldJournalScreenState extends State<_JournalScreen> {
  static const _uuid = Uuid();
  Project? _cut;
  late final _dao = WeldJournalDao(owner: widget.session.captureOwner);
  late final _settingsDao =
      WeldJournalSettingsDao(owner: widget.session.captureOwner);

  /// Every entry, soft-deleted included, in natural weld-number order.
  List<WeldEntry> _entries = [];
  Map<String, ScanSheetSnapshot> _pages = const {};
  Map<String, WeldJournalProjectSettings> _settings = const {};

  /// WPS / qualification check per weld id (live welds only). Empty when the
  /// WPS library and the qualification register are both empty — nothing to
  /// check, nothing to show.
  Map<String, WeldCompliance> _compliance = const {};

  /// Coupon log rows by id (deleted included) — the live coupon link.
  /// `null` when the log could not be read.
  Map<String, CouponEntry>? _coupons;
  late WeldJournalFilter _filter = widget.initialFilter;
  late final _query = TextEditingController(text: _filter.query);
  String _lastWeldId = '';
  int _loadVersion = 0;
  bool _loading = true;
  bool _loadFailed = false;
  bool _exporting = false;

  String _tr(String pl, String en) => context.tr(pl: pl, en: en);

  /// Stamp recorded as "who" in the history.
  String get _stamp => WelderIdentityService.instance.current?.stamp ?? '';

  @override
  void initState() {
    super.initState();
    _load();
    // Hydrates the identity cache so the stamp is there for the first save.
    WelderIdentityService.instance.get().then((_) {
      if (mounted && widget.session.isCurrent) setState(() {});
    }).catchError((Object e) {
      debugPrint('[weld_journal] identity load failed: $e');
    });
  }

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  void _clearSearch() {
    _query.clear();
    setState(() => _filter = _filter.copyWith(query: ''));
  }

  void _showAllWelds() {
    FocusScope.of(context).unfocus();
    _query.clear();
    setState(() => _filter = const WeldJournalFilter());
  }

  Future<void> _load() async {
    if (!mounted || !widget.session.isCurrent) return;
    final version = ++_loadVersion;
    setState(() => _loading = true);
    try {
      // Log kuponów czytany równolegle z dziennikiem (bez dodatkowego
      // czekania na liście).
      final couponsFuture = CouponDao()
          .listAll(includeDeleted: true)
          .then<List<CouponEntry>?>((v) => v, onError: (Object e) {
        debugPrint('[weld_journal] coupon log load failed: $e');
        return null;
      });
      final id = widget.cutProjectId;
      final cut = id == null ? null : await ProjectDao().getById(id);
      if (id != null && cut == null) throw StateError('CUT project unavailable');
      final snapshot = await _dao.review(cutId: id);
      final all = snapshot.entries;
      var settings = const <String, WeldJournalProjectSettings>{};
      try {
        // Global journal settings are keyed by name, not by project ID.
        if (id == null) settings = await _settingsDao.listAll();
      } catch (e) {
        debugPrint('[weld_journal] settings load failed: $e');
      }
      final defaults = await loadWeldDefaults();
      final compliance = await _assess(all);
      final couponList = await couponsFuture;
      final coupons =
          couponList == null ? null : {for (final c in couponList) c.id: c};
      if ((!mounted || !widget.session.isCurrent)) return;
      if (version != _loadVersion) return;
      setState(() {
        _cut = cut;
        _entries = all;
        _pages = snapshot.pages;
        _settings = settings;
        _compliance = compliance;
        _coupons = coupons;
        _lastWeldId = defaults.lastWeldId;
        _loading = false;
        _loadFailed = false;
      });
    } catch (e) {
      // A locked DB or a half-applied migration used to strand the spinner
      // forever. Surface a retry instead.
      debugPrint('WeldJournal load error: $e');
      if (!mounted || !widget.session.isCurrent || version != _loadVersion) return;
      setState(() {
        _loading = false;
        _loadFailed = true;
      });
    }
  }

  /// One read of the WPS library and the qualification register for the
  /// whole list. A failure only hides the badges.
  Future<Map<String, WeldCompliance>> _assess(List<WeldEntry> all) async {
    try {
      final wpsDao = WpsDao();
      final versionsFuture = wpsDao.versionsByWps();
      final certificatesFuture =
          WelderQualificationService.instance.listCertificates();
      final library = await wpsDao.listAll();
      final versions = await versionsFuture;
      final certificates = await certificatesFuture;
      if (library.isEmpty && certificates.isEmpty) return const {};
      final rows = [for (final e in all) e.toRow()];
      final cache = <String, List<JournalWeld>>{};
      final today = DateTime.now();
      return {
        for (final e in all)
          if (!e.isDeleted)
            e.id: assessWeldCompliance(
              entry: e,
              wpsLibrary: library,
              certificates: certificates,
              journalRows: rows,
              defaultStamp: _stamp,
              today: today,
              journalCache: cache,
              wpsVersions: versions,
            ),
      };
    } catch (e) {
      debugPrint('[weld_journal] compliance badges failed: $e');
      return const {};
    }
  }

  List<WeldEntry> get _visible => filterWeldEntries(_entries, _filter, pages: _pages);

  /// Document-consistency issues of [e] (with the live coupon).
  List<WeldConsistencyIssue> _issuesOf(WeldEntry e) {
    final coupons = _coupons;
    return weldConsistencyIssues(e,
        coupon: coupons?[e.couponId],
        couponKnown: coupons != null,
        today: DateTime.now());
  }

  /// Most frequent stamp in the journal — a hint for the identity banner.
  String get _likelyStamp {
    final counts = <String, int>{};
    for (final e in _entries) {
      for (final s in e.stamps) {
        final k = s.toUpperCase();
        counts[k] = (counts[k] ?? 0) + 1;
      }
    }
    if (counts.isEmpty) return '';
    return (counts.entries.toList()..sort((a, b) => b.value - a.value))
        .first
        .key;
  }

  Future<void> _openIdentity() async {
    if (!widget.session.isCurrent) return;
    await Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => const WelderIdentitySetupScreen(),
    ));
    await WelderIdentityService.instance.get();
    if (mounted && widget.session.isCurrent) await _load();
  }

  /// Everything the filter selects except the status — what the badges and
  /// the NDT summary count, so tapping a status chip does not zero them.
  List<WeldEntry> get _scope =>
      filterWeldEntries(_entries, _filter.copyWith(status: 'ALL'), pages: _pages);

  List<String> _distinct(Iterable<String> values) {
    final seen = <String>{};
    final out = <String>[];
    for (final v in values) {
      final t = v.trim();
      if (t.isEmpty || !seen.add(t.toLowerCase())) continue;
      out.add(t);
    }
    out.sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    return out;
  }

  List<String> get _journalProjects =>
      _distinct(_entries.map((e) => e.projectName));

  List<String> get _journalWelders =>
      _distinct(_entries.expand((e) => e.stamps));

  Map<String, double?> get _targets => {
        for (final s in _settings.entries) s.key: s.value.volumetricTargetPct,
      };

  WeldEntry? get _lastWeld {
    // A project filter defines the job to continue. Don't offer a copy
    // of a weld from the previous job, even when the new list is empty.
    final project = WeldJournalFilter(project: _filter.project);
    for (final e in _entries) {
      if (e.id == _lastWeldId && project.matches(e)) return e;
    }
    return null;
  }

  // ── Build ───────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final visible = _visible;
    final scope = _scope;
    var ok = 0, nok = 0, pending = 0;
    for (final e in scope) {
      switch (e.status) {
        case WeldStatus.ok:
          ok++;
        case WeldStatus.nok:
          nok++;
        case WeldStatus.pending:
          pending++;
      }
    }
    final stats = computeWeldJournalStats(scope, volumetricTargets: _targets);
    final searching = _filter.query.trim().isNotEmpty;
    final otherFilters = _filter.copyWith(query: '');
    final describe = otherFilters
        .copyWith(status: 'ALL')
        .describe(en: AppLanguageController.isEnglish);
    final last = _lastWeld;
    final compact = MediaQuery.sizeOf(context).width <
        345 * MediaQuery.textScalerOf(context).scale(14) / 14;
    final actionLabel = last == null
        ? _tr('Nowa spoina', 'New weld')
        : '${_tr('Następna po', 'Next after')} ${last.weldNo}';

    return Scaffold(
      appBar: workshopAppBar(context,
        title: Text(_tr('Dziennik spoin', 'Weld journal')),
        actions: [
          HelpButton(help: kHelpWeldJournal),
          IconButton(
            icon: const Icon(Icons.table_view_outlined),
            tooltip: _tr('Eksport CSV (Excel)', 'Export CSV (Excel)'),
            onPressed: _exporting || _loading || _loadFailed ? null : _exportCsv,
          ),
          IconButton(
            icon: const Icon(Icons.picture_as_pdf_outlined),
            tooltip: _tr('Eksport PDF', 'Export PDF'),
            onPressed: _exporting || _loading || _loadFailed ? null : _exportPdf,
          ),
          PopupMenuButton<String>(
            tooltip: _tr('Więcej', 'More'),
            onSelected: (v) => switch (v) {
              'new' => _newWeld(),
              'settings' => _openProjectSettings(),
              'progress' => Navigator.of(context).push(
                  MaterialPageRoute(builder: (_) => const ProgressPage())),
              _ => null,
            },
            itemBuilder: (_) => [
              if (_cut == null) PopupMenuItem(
                  value: 'progress',
                  child: Text(_tr('Postęp robót (DI, spawacze, prognoza)',
                      'Work progress (DI, welders, forecast)'))),
              PopupMenuItem(
                  value: 'new',
                  enabled: !_loading && !_loadFailed,
                  child: Text(_tr('Nowa spoina (pusta)', 'New weld (blank)'))),
              if (_cut == null) PopupMenuItem(
                  value: 'settings',
                  child: Text(_tr('Ustawienia projektu (PDF, cel RT/UT)',
                      'Project settings (PDF, RT/UT target)'))),
            ],
          ),
        ],
      ),
      body: WorkspaceBody(
          maxWidth: 960,
          child: _loading
              ? const Center(child: CircularProgressIndicator(color: kArc))
              : _loadFailed
                  ? Center(child: SingleChildScrollView(child: EmptyState(
                    icon: Icons.storage_outlined,
                    title: context.tr(pl: 'Nie udało się wczytać dziennika', en: 'Could not load the weld journal'),
                    actionLabel: context.tr(pl: 'Ponów odczyt', en: 'Retry loading'),
                    onAction: _load,
                  )))
                  : CustomScrollView(
                      slivers: [
                        SliverToBoxAdapter(child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                    if (_cut?.scanOmissions case final skipped?)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(14, 12, 14, 0),
                        child: ScanImportNotice(omissions: skipped),
                      ),
                    if (_cut case final cut?)
                      Container(
                        key: const ValueKey('journal-cut-scope'),
                        margin: const EdgeInsets.fromLTRB(14, 12, 14, 0),
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                        decoration: BoxDecoration(
                          color: Theme.of(context).colorScheme.secondaryContainer,
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Text([
                          'CUT', _cutName(cut),
                          if (cutSheetCaption(cut.printedSheet,
                              english: context.language == AppLanguage.en,
                              edited: cut.sheetEdited) case final value?)
                            value,
                          if (cut.name != null && cut.lineNo != null) cut.lineNo!,
                          if (cut.identity.isoWithRev(english: AppLanguageController.isEnglish) case final iso?)
                            iso,
                          _tr('Tylko przypisane spoiny', 'Linked welds only'),
                        ].join(' · '), style: TextStyle(
                          color: Theme.of(context).colorScheme.onSecondaryContainer,
                          fontWeight: FontWeight.w600,
                        )),
                      ),
                    if (_entries.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(14, 12, 14, 0),
                        child: TextField(
                          controller: _query,
                          key: const ValueKey('weld-journal-search'),
                          textInputAction: TextInputAction.search,
                          decoration: InputDecoration(
                            labelText: _tr('Szukaj spoiny', 'Find a weld'),
                            hintText: _pages.isEmpty
                                ? _tr('Numer spoiny, linii lub ISO', 'Weld, line or ISO number')
                                : _tr('Np. FW017 arkusz 03', 'E.g. FW017 sheet 03'),
                            prefixIcon: const Icon(Icons.search),
                            suffixIcon: _query.text.isEmpty ? null : IconButton(
                              tooltip: _tr('Wyczyść wyszukiwanie', 'Clear search'),
                              icon: const Icon(Icons.close),
                              onPressed: _clearSearch,
                            ),
                          ),
                          onChanged: (v) => setState(() => _filter = _filter.copyWith(query: v)),
                        ),
                      ),
                    if (!searching && _stamp.isEmpty && _entries.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(14, 10, 14, 0),
                        child: Material(
                          color: kWarn.withValues(alpha: 0.12),
                          borderRadius: BorderRadius.circular(10),
                          child: ListTile(
                            key: const ValueKey('weld-journal-stamp-banner'),
                            leading:
                                const Icon(Icons.badge_outlined, color: kWarn),
                            title: Text(
                              _tr(
                                'Ustaw stempel spawacza',
                                'Set your welder stamp',
                              ),
                              style: const TextStyle(fontSize: 13),
                            ),
                            subtitle: compact || _likelyStamp.isEmpty
                                ? null
                                : Text(_tr(
                                    'Najczęstszy w dzienniku: $_likelyStamp',
                                    'Most frequent in the journal: '
                                        '$_likelyStamp')),
                            trailing: const Icon(Icons.chevron_right),
                            onTap: _openIdentity,
                          ),
                        ),
                      ),
                    if (!searching && !_filter.deleted)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(14, 12, 14, 6),
                        child: LayoutBuilder(builder: (context, bounds) {
                          final scale = MediaQuery.textScalerOf(context).scale(12) / 12;
                          final count = bounds.maxWidth < 260 * scale ? 2 : 4;
                          final width = (bounds.maxWidth - (count - 1) * 8) / count;
                          return Wrap(spacing: 8, runSpacing: 8, children: [
                            for (final (label, value, color) in [
                              (_tr('Razem', 'Total'), scope.length, kTextSec),
                              ('OK', ok, kPass),
                              ('NOK', nok, kFail),
                              (_tr('Oczekuje', 'Pending'), pending, kArc),
                            ])
                              SizedBox(width: width, child: _StatBadge(label, '$value', color)),
                          ]);
                        }),
                      ),
                    // Status chips + filters — every one ≥ 48 dp for gloves.
                    Padding(
                      padding: EdgeInsets.fromLTRB(14, searching ? 8 : 0, 14, 0),
                      child: Wrap(spacing: 8, runSpacing: 4, children: [
                        for (final (status, label, colour) in [
                          ('ALL', _tr('Wszystkie', 'All'), kArc),
                          (WeldStatus.ok, 'OK', kPass),
                          (WeldStatus.nok, 'NOK', kFail),
                          (WeldStatus.pending, _tr('Oczekuje', 'Pending'), kArc),
                        ])
                          WjChoiceChip(
                            label: label,
                            color: colour,
                            selected: _filter.status == status,
                            onTap: () => setState(() => _filter = _filter.copyWith(status: status)),
                          ),
                        WjChoiceChip(
                          icon: Icons.filter_list,
                          label: otherFilters.extraFilterCount == 0
                              ? _tr('Filtry', 'Filters')
                              : '${_tr('Filtry', 'Filters')} '
                                  '(${otherFilters.extraFilterCount})',
                          selected: otherFilters.extraFilterCount > 0,
                          onTap: _openFilters,
                        ),
                      ]),
                    ),
                    if (searching && visible.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(14, 8, 14, 0),
                        child: Text(_tr('Znalezione spoiny: ${visible.length}',
                            'Matching welds: ${visible.length}'),
                            style: Theme.of(context).textTheme.labelLarge),
                      ),
                    if (describe.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(14, 6, 14, 0),
                        child: Text(
                          describe,
                          style: const TextStyle(fontSize: 12, color: kArc),
                        ),
                      ),
                    if (!searching && !_filter.deleted && scope.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(14, 6, 14, 0),
                        child: InkWell(
                          onTap: () => showWeldSummarySheet(context,
                              stats: stats, scopeDescription: describe),
                          borderRadius: BorderRadius.circular(8),
                          child: Container(
                            constraints:
                                const BoxConstraints(minHeight: kMinTapTarget),
                            padding: const EdgeInsets.symmetric(
                                horizontal: 12, vertical: 6),
                            decoration: BoxDecoration(
                              color: kCard,
                              borderRadius: BorderRadius.circular(8),
                              border: Border.all(color: kBorder),
                            ),
                            child: Row(children: [
                              const Icon(Icons.analytics_outlined,
                                  size: 18, color: kArc),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  'NDT: ${weldStatsLine(context, stats)}',
                                  style: const TextStyle(
                                      fontSize: 12, color: kTextSec),
                                ),
                              ),
                              const Icon(Icons.chevron_right,
                                  size: 18, color: kTextSec),
                            ]),
                          ),
                        ),
                      ),
                    const SizedBox(height: 8),
                          ],
                        )),
                        if (visible.isEmpty)
                          SliverFillRemaining(
                            hasScrollBody: false,
                            child: EmptyState(
                                onAction: _entries.isEmpty ? null : _showAllWelds,
                                actionLabel: _entries.isEmpty
                                    ? null
                                    : _tr('Pokaż wszystkie spoiny', 'Show all welds'),
                                actionIcon: Icons.filter_alt_off_outlined,
                                icon: _entries.isEmpty
                                    ? Icons.assignment_outlined
                                    : Icons.search_off_outlined,
                                title: _entries.isEmpty
                                    ? _tr('Brak spoin', 'No welds yet')
                                    : _tr('Żadna spoina nie pasuje do filtrów.',
                                        'No weld matches the filters.'),
                                subtitle: _entries.isEmpty
                                    ? _tr(
                                        'Dodaj pierwszą spoinę przyciskiem „Nowa spoina”.',
                                        'Use New weld to record your first weld.')
                                    : null,
                            ),
                          )
                          else
                            SliverPadding(
                              padding: EdgeInsets.fromLTRB(14, 0, 14, 12 + MediaQuery.viewPaddingOf(context).bottom),
                              sliver: SliverList.separated(
                              itemCount: visible.length,
                              separatorBuilder: (_, __) =>
                                  const SizedBox(height: 8),
                              itemBuilder: (_, i) {
                                final e = visible[i];
                                return _WeldTile(
                                  entry: e,
                                  page: _pages[e.projectId],
                                  compliance: _compliance[e.id],
                                  issues: e.isDeleted ? const [] : _issuesOf(e),
                                  onTap: () => _openEditor(e, isNew: false),
                                  onStatusTap: e.isDeleted
                                      ? null
                                      : () => _changeStatus(e),
                                  onAction: (a) => _onTileAction(e, a),
                                );
                              },
                              ),
                            ),
                      ],
                    )),
      // Keep the action outside the scrollable list. A floating overlay
      // used to cover the last row's menu and filters on short screens.
      bottomNavigationBar: searching || _filter.deleted || _loading || _loadFailed
          ? null
          : SafeArea(
              top: false,
              minimum: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
              child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                Flexible(
                  child: FloatingActionButton.extended(
                    onPressed: () => last == null ? _newWeld() : _nextAfter(last),
                    icon: Icon(last == null ? Icons.add : Icons.skip_next),
                    tooltip: actionLabel,
                    label: ConstrainedBox(
                      constraints: BoxConstraints(
                          maxWidth: (MediaQuery.sizeOf(context).width -
                                  MediaQuery.paddingOf(context).horizontal - 120)
                              .clamp(64.0, 480.0)),
                      child: Text(
                        compact && last != null
                            ? _tr('Następna spoina', 'Next weld')
                            : actionLabel,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    backgroundColor: kArc,
                    foregroundColor: kOnArc,
                    elevation: 0,
                  ),
                ),
              ]),
            ),
    );
  }

  // ── Actions ─────────────────────────────────────────────────────────────

  Future<void> _openFilters() async {
    if (!widget.session.isCurrent) return;
    final f = await showWeldFilterSheet(
      context,
      filter: _filter,
      projects: _journalProjects,
      welders: _journalWelders,
    );
    if (f != null && mounted && widget.session.isCurrent) {
      if (_query.text != f.query) _query.text = f.query;
      setState(() => _filter = f);
    }
  }

  String _cutName(Project cut) => (cut.name ?? '').trim().isNotEmpty
      ? cut.name!.trim()
      : cut.lineNo ?? cut.isoNo ?? 'CUT';

  /// A blank form keeps the job and numbering only. Copying process,
  /// WPS or material is reserved for the explicit "Next after" action.
  Future<void> _newWeld() async {
    if (!widget.session.isCurrent) return;
    final cut = _cut;
    final project = cut != null ? _cutName(cut) : _filter.project.isNotEmpty
        ? _filter.project
        : await loadLastWeldProject();
    if ((!mounted || !widget.session.isCurrent)) return;
    final e = newWeldFromDefaults(
      WeldEntryDefaults(
        pipeName: cut?.lineNo ?? '',
        isoDrawing: cut?.isoNo ?? '',
        isoRev: cut?.isoRev ?? '',
      ),
      id: _uuid.v4(),
      weldNo: suggestNextWeldNo(_entries, projectName: project),
      date: isoDate(DateTime.now()),
      stamp: _stamp,
      projectName: project,
      projectId: cut?.id,
    );
    await _openEditor(e, isNew: true);
  }

  /// "Następna spoina": copies [prev] and increments its number; falls back
  /// to the project's next free number when that one is taken.
  Future<void> _nextAfter(WeldEntry prev) async {
    if (!widget.session.isCurrent) return;
    final inc = incrementWeldNo(prev.weldNo);
    final project = prev.projectName.trim().toLowerCase();
    // Taken = used in the project by any entry, deleted ones included.
    final taken = inc != null &&
        _entries.any((e) =>
            e.projectName.trim().toLowerCase() == project &&
            e.weldNo.trim().toUpperCase() == inc.toUpperCase());
    final weldNo = inc != null && !taken
        ? inc
        : suggestNextWeldNo(_entries, projectName: prev.projectName);
    final e = nextWeldFrom(prev,
        id: _uuid.v4(),
        weldNo: weldNo,
        date: isoDate(DateTime.now()),
        stamp: _stamp);
    await _openEditor(e, isNew: true);
  }

  Future<void> _openEditor(WeldEntry e, {required bool isNew}) async {
    if (!widget.session.isCurrent) return;
    final result = await showWeldEditor(
      context,
      initial: e,
      lockProject: _cut != null,
      isNew: isNew,
      journal: _entries,
      journalProjects: _journalProjects,
      stamp: _stamp,
      dao: _dao,
    );
    if (!mounted || !widget.session.isCurrent || (isNew && result == null)) return;
    await _load();
    if (!mounted || !widget.session.isCurrent || result == null) return;
    if (result.next) await _nextAfter(result.saved);
  }

  Future<void> _changeStatus(WeldEntry e) async {
    if (!widget.session.isCurrent) return;
    final picked = await showWeldStatusDialog(context,
        weldNo: e.weldNo, current: e.status);
    if (picked == null || (!mounted || !widget.session.isCurrent)) return;
    // Status OK przy NDT NOK / badaniu bez wyniku / kuponie NOK itd. — jawne
    // ostrzeżenie; „Zmień mimo to” trafia do historii.
    final fresh = newConsistencyIssues(
        _issuesOf(e), _issuesOf(e.copyWith(status: picked)));
    String? warning;
    if (fresh.isNotEmpty) {
      final en = AppLanguageController.isEnglish;
      final go = await showJournalDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(_tr('Niespójny dokument odbiorowy',
              'Inconsistent acceptance record')),
          content: Text(fresh.map((i) => '• ${i.text(en: en)}').join('\n')),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(_tr('Anuluj', 'Cancel')),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(_tr('Zmień mimo to', 'Change anyway')),
            ),
          ],
        ),
      );
      if (go != true || (!mounted || !widget.session.isCurrent)) return;
      warning = consistencyHistoryText(fresh, en: en);
    }
    try {
      await _dao.setStatus(e.id, picked, by: _stamp, warning: warning);
    } catch (err) {
      debugPrint('WeldJournal setStatus error: $err');
      if ((!mounted || !widget.session.isCurrent)) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(_tr('Nie udało się zmienić statusu spoiny.',
            'Failed to update weld status.')),
      ));
      return;
    }
    await _load();
  }

  Future<void> _onTileAction(WeldEntry e, _TileAction a) async {
    if (!widget.session.isCurrent) return;
    switch (a) {
      case _TileAction.status:
        await _changeStatus(e);
      case _TileAction.next:
        await _nextAfter(e);
      case _TileAction.repair:
        await _repair(e);
      case _TileAction.history:
        await showWeldHistorySheet(context,
            weldId: e.id, weldNo: e.weldNo, dao: _dao);
      case _TileAction.delete:
        await _delete(e);
      case _TileAction.restore:
        await _restore(e);
    }
  }

  Future<void> _repair(WeldEntry e) async {
    if (!widget.session.isCurrent) return;
    final next = 'R${e.nextRepairNumber}';
    final input = await showWeldRepairDialog(context,
        weldNo: e.weldNo,
        nextLabel: next,
        earliestDate: e.earliestRepairDate,
        repairsSoFar: e.repairs.length);
    if (input == null || (!mounted || !widget.session.isCurrent)) return;
    try {
      final r = await _dao.addRepair(e.id,
          date: input.date, reason: input.reason, by: _stamp);
      await _load();
      if ((!mounted || !widget.session.isCurrent)) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(_tr(
            'Zapisano naprawę ${r.label} spoiny ${e.weldNo}. Spoina czeka na '
                'ponowne badanie.',
            'Repair ${r.label} of weld ${e.weldNo} saved. The weld awaits '
                're-examination.')),
      ));
    } catch (err) {
      debugPrint('WeldJournal repair error: $err');
      if ((!mounted || !widget.session.isCurrent)) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(_tr(
            'Nie udało się zapisać naprawy.', 'Failed to save the repair.')),
      ));
    }
  }

  Future<void> _delete(WeldEntry e) async {
    if (!widget.session.isCurrent) return;
    final ok = await showJournalDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(_tr('Usuń spoinę', 'Delete weld')),
        content: Text(_tr(
          'Usunąć spoinę ${e.weldNo}? Wpis zniknie z listy i z eksportu, ale '
              'zostanie w historii — przywrócisz go filtrem „Pokaż usunięte”.',
          'Delete weld ${e.weldNo}? It disappears from the list and the '
              'export but stays in the history — restore it with the '
              '"Show deleted" filter.',
        )),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(_tr('Anuluj', 'Cancel'))),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
                backgroundColor: kFail, foregroundColor: Colors.white),
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(_tr('Usuń', 'Delete')),
          ),
        ],
      ),
    );
    if (ok != true || (!mounted || !widget.session.isCurrent)) return;
    try {
      await _dao.softDelete(e.id, by: _stamp);
    } catch (err) {
      debugPrint('WeldJournal delete error: $err');
      if ((!mounted || !widget.session.isCurrent)) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content:
            Text(_tr('Nie udało się usunąć spoiny.', 'Failed to delete weld.')),
      ));
      return;
    }
    await _load();
    if ((!mounted || !widget.session.isCurrent)) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(
          _tr('Usunięto spoinę ${e.weldNo}.', 'Weld ${e.weldNo} deleted.')),
      action: SnackBarAction(
        label: _tr('Cofnij', 'Undo'),
        onPressed: () => _restore(e, quiet: true),
      ),
    ));
  }

  Future<void> _restore(WeldEntry e, {bool quiet = false}) async {
    if (!widget.session.isCurrent) return;
    try {
      await _dao.restore(e.id, by: _stamp);
    } catch (err) {
      debugPrint('WeldJournal restore error: $err');
    }
    await _load();
    if (quiet || (!mounted || !widget.session.isCurrent)) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(
          _tr('Przywrócono spoinę ${e.weldNo}.', 'Weld ${e.weldNo} restored.')),
    ));
  }

  Future<void> _openProjectSettings() async {
    if (!widget.session.isCurrent) return;
    var project = _filter.project;
    if (project.isEmpty) {
      final projects = _journalProjects;
      if (projects.isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(_tr('Najpierw zapisz spoinę z nazwą projektu.',
              'Save a weld with a project name first.')),
        ));
        return;
      }
      final picked = projects.length == 1
          ? projects.single
          : await showJournalDialog<String>(
              context: context,
              builder: (ctx) => SimpleDialog(
                title: Text(_tr('Który projekt?', 'Which project?')),
                children: [
                  for (final p in projects)
                    SimpleDialogOption(
                      onPressed: () => Navigator.pop(ctx, p),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 10),
                        child: Text(p),
                      ),
                    ),
                ],
              ),
            );
      if (picked == null || (!mounted || !widget.session.isCurrent)) return;
      project = picked;
    }
    final saved = await showWeldProjectSettingsSheet(context,
        projectName: project, dao: _settingsDao);
    if (saved == true) await _load();
  }

  // ── Export — exactly the visible set ───────────────────────────────────

  bool _hasSomethingToExport(List<WeldEntry> visible) {
    if (visible.isNotEmpty) return true;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content:
          Text(_tr('Brak spoin do wyeksportowania.', 'No welds to export.')),
    ));
    return false;
  }

  /// Settings of the one project the export covers, if it covers one.
  WeldJournalPdfHeader _pdfHeader(List<WeldJournalRecord> records) {
    final cut = _cut;
    if (cut != null) {
      // Identify the CUT source, never apply client/targets from a namesake.
      return WeldJournalPdfHeader(projectTitle: [
        'CUT', cut.name, cut.lineNo, cut.identity.isoWithRev(english: true),
        cut.scanOmissions?.description(english: AppLanguageController.isEnglish, compact: true),
      ].whereType<String>().where((s) => s.trim().isNotEmpty).join(' · '));
    }
    final keys = records
        .map((r) => WeldJournalProjectSettings.keyFor(r.projectName))
        .toSet();
    if (keys.length != 1) return const WeldJournalPdfHeader();
    final s = _settings[keys.single];
    if (s != null) return WeldJournalPdfHeader.fromSettings(s);
    return WeldJournalPdfHeader(projectTitle: records.first.projectName.trim());
  }

  Future<void> _runExport(Future<void> Function() job) async {
    if (!widget.session.isCurrent) return;
    if (_exporting) return;
    setState(() => _exporting = true);
    try {
      await job();
    } catch (err) {
      debugPrint('WeldJournal export error: $err');
      if (mounted && widget.session.isCurrent) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(_tr('Nie udało się wyeksportować dziennika.',
              'Failed to export the journal.')),
        ));
      }
    } finally {
      if (mounted && widget.session.isCurrent) {
        setState(() => _exporting = false);
      }
    }
  }

  /// QC remarks and history lines of the exported welds (v25).
  Future<(Map<String, List<String>>, Map<String, List<String>>)>
      _exportExtras(List<WeldEntry> visible, {required bool en}) async {
    // Never silently omit the audit trail if SQLite is temporarily unavailable.
    final history = await _dao.historyFor(visible.map((e) => e.id));
    if (!mounted || !widget.session.isCurrent) {
      throw StateError('Journal session closed during export');
    }
    final remarks = <String, List<String>>{};
    final lines = <String, List<String>>{};
    for (final e in visible) {
      final h = history[e.id] ?? const <WeldHistoryEntry>[];
      remarks[e.id] = weldQcRemarks(
        current: [
          ...?_compliance[e.id]?.warningLines(en: en),
          for (final i in _issuesOf(e)) i.text(en: en),
        ],
        history: h,
      );
      lines[e.id] = weldHistoryLines(h, en: en);
    }
    return (remarks, lines);
  }

  // A weld can be reassigned from the global journal without changing its
  // name. Refuse an out-of-date project export even if the labels still match.
  Future<bool> _sameJournal(Project? cut, WeldJournalFilter filter,
      List<WeldEntry> visible) async {
    if (cut != null) {
      final current = await ProjectDao().getById(cut.id);
      if (!mounted || !widget.session.isCurrent || current == null ||
          cut.name != current.name || cut.identity != current.identity ||
          cut.scanRef != current.scanRef || cut.printedSheet != current.printedSheet ||
          cut.sheetEdited != current.sheetEdited ||
          cut.scanOmissions?.encode() != current.scanOmissions?.encode()) {
        return false;
      }
    }
    final freshView = await _dao.review(cutId: cut?.id);
    final currentRows = cut == null
        ? filterWeldEntries(freshView.entries, filter, pages: freshView.pages)
        : freshView.entries;
    final linked = {for (final e in currentRows) e.id: e};
    final shown = cut == null ? visible : _entries;
    if (linked.length != shown.length) return false;
    for (final old in shown) {
      if (freshView.pages[old.projectId] != _pages[old.projectId]) return false;
      final fresh = linked[old.id];
      if (fresh == null || !mapEquals(old.toRow(), fresh.toRow()) ||
          old.repairs.length != fresh.repairs.length) {
        return false;
      }
      for (final (i, repair) in old.repairs.indexed) {
        if (!mapEquals(repair.toRow(), fresh.repairs[i].toRow())) return false;
      }
    }
    return true;
  }

  Future<void> _exportCsv() => _export(pdf: false);
  Future<void> _exportPdf() => _export(pdf: true);

  Future<void> _export({required bool pdf}) async {
    if (!widget.session.isCurrent || _exporting || _loading || _loadFailed) return;
    // Capture the selection before reading history. Typing in search while
    // SQLite is busy must not change the report or mix two jobs.
    final filter = _filter;
    final visible = _visible;
    if (!_hasSomethingToExport(visible)) return;
    final en = AppLanguageController.isEnglish;
    final version = _loadVersion;
    await _runExport(() async {
      final cut = _cut;
      Future<bool> stillCurrent() async {
        if (!mounted || !widget.session.isCurrent) return false;
        if (await _sameJournal(cut, filter, visible) && version == _loadVersion &&
            mounted && widget.session.isCurrent) {
          return true;
        }
        if (!mounted || !widget.session.isCurrent) return false;
        await _load();
        if (!mounted || !widget.session.isCurrent || _loadFailed) return false;
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(_tr(
          'Zmieniono projekt lub dziennik. Sprawdź wpisy i ponów eksport.',
          'Project or journal changed. Review the entries and export again.'))));
        return false;
      }
      if (!await stillCurrent()) return;
      final (remarks, history) = await _exportExtras(visible, en: en);
      if (!mounted || !widget.session.isCurrent) return;
      if (_loadVersion != version) {
        throw StateError('Journal changed during export');
      }
      final records = weldJournalExportRecords(visible, filter,
          qcRemarks: remarks, history: history, pages: _pages);
      if (pdf) {
        await WeldJournalExport.sharePdf(
          records: records,
          filterLabel: filter.fileTag,
          validateOwner: widget.session.requireCurrent,
          stillCurrent: stillCurrent,
          filterDescription: filter.describe(en: en),
          header: _pdfHeader(records),
          welderFallback: _stamp,
        );
      } else {
        await WeldJournalExport.shareCsv(
          records: records,
          filterLabel: filter.fileTag,
          validateOwner: widget.session.requireCurrent,
          stillCurrent: stillCurrent,
        );
      }
    });
  }
}

// ── Weld tile ─────────────────────────────────────────────────────────────

enum _TileAction { status, next, repair, history, delete, restore }

class _WeldTile extends StatelessWidget {
  final WeldEntry entry;
  final ScanSheetSnapshot? page;
  final WeldCompliance? compliance;

  /// Document-consistency issues (v25).
  final List<WeldConsistencyIssue> issues;
  final VoidCallback onTap;
  final VoidCallback? onStatusTap;
  final ValueChanged<_TileAction> onAction;

  const _WeldTile({
    required this.entry,
    this.page,
    this.compliance,
    this.issues = const [],
    required this.onTap,
    required this.onStatusTap,
    required this.onAction,
  });

  @override
  Widget build(BuildContext context) {
    final e = entry;
    final color = e.isDeleted ? kTextMut : weldStatusColor(e.status);
    final ndt = [
      for (final n in e.ndt.entries)
        if (n.value.hasResult)
          '${n.key.name.toUpperCase()} ${n.value.result}'
        else if (n.value.isAwaiting)
          '${n.key.name.toUpperCase()} …',
    ];
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: Container(
        padding: const EdgeInsets.fromLTRB(8, 8, 0, 8),
        decoration: BoxDecoration(
          color: kCard,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: color.withValues(alpha: 0.35)),
        ),
        child: Row(
          children: [
            // Status badge: opens the confirmed status dialog — it no longer
            // cycles the status on a tap.
            Semantics(
              button: onStatusTap != null,
              label: context.tr(
                  pl: 'Status ${e.status} — zmień',
                  en: 'Status ${e.status} — change'),
              child: InkWell(
                onTap: onStatusTap,
                borderRadius: BorderRadius.circular(10),
                child: Container(
                  width: 52,
                  height: 52,
                  decoration: BoxDecoration(
                    color: color.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Icon(
                      e.isDeleted
                          ? Icons.delete_outline
                          : weldStatusIcon(e.status),
                      color: color,
                      size: 24),
                ),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: 8,
                    children: [
                      Text(
                        e.weldNo,
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w800,
                          color: kText,
                          decoration:
                              e.isDeleted ? TextDecoration.lineThrough : null,
                        ),
                      ),
                      if (e.repairs.isNotEmpty)
                        Text(e.repairs.last.label,
                            style: const TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w800,
                                color: kWarn)),
                      if (e.projectName.isNotEmpty)
                        Text(e.projectName,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 12, color: kTextSec)),
                    ],
                  ),
                  if (page case final sheet?) ...[
                    const SizedBox(height: 4),
                    Text(
                      cutSheetCaption(sheet.label,
                          english: context.language == AppLanguage.en,
                          edited: sheet.edited) ??
                          (sheet.label == null
                            ? context.tr(pl:'Numer arkusza usunięty', en:'Sheet number cleared')
                            : context.tr(pl:'Sprawdź numer arkusza w CUT', en:'Check the sheet in CUT')),
                      key: ValueKey('journal-sheet-${e.id}'),
                      style: const TextStyle(fontWeight: FontWeight.w700, color: kText),
                    ),
                  ],
                  const SizedBox(height: 2),
                  Text(
                    [
                      if (e.pipeName.isNotEmpty) e.pipeName,
                      if (e.isoDrawing.isNotEmpty)
                        [e.isoDrawing, e.isoRev]
                            .where((s) => s.isNotEmpty)
                            .join(' rev. '),
                      if (e.jointType != WeldJointType.branch) ...[
                        if (e.od.isNotEmpty) 'OD ${_localizedNum(e.od)}',
                        if (e.t.isNotEmpty) 't ${_localizedNum(e.t)}',
                      ],
                      if (e.material.isNotEmpty) e.material,
                      if (e.method.isNotEmpty) e.method,
                    ].join('  ·  '),
                    // A long ISO number must not push the pipe dimensions
                    // off the tile when comparing two sheets on a phone.
                    maxLines: page == null ? 2 : 5,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 12, color: kTextMut),
                  ),
                  if (e.jointType == WeldJointType.branch)
                    Text(
                      [
                        context.tr(pl: 'Króciec', en: 'Branch'),
                        e.od.isEmpty ? '—' : 'Ø${_localizedNum(e.od)}',
                        if (e.t.isNotEmpty) 't\u00a0${_localizedNum(e.t)}',
                        if (e.headerOd.isNotEmpty)
                          context.tr(pl: '\nGłówna Ø${_localizedNum(e.headerOd)}',
                              en: '\nHeader Ø${_localizedNum(e.headerOd)}'),
                      ].join(' '),
                      style: const TextStyle(fontSize: 12,
                          fontWeight: FontWeight.w700, color: kText),
                    ),
                  if (e.date.isNotEmpty || e.stamps.isNotEmpty || ndt.isNotEmpty)
                    Text(
                      [
                        if (e.date.isNotEmpty) e.date,
                        if (e.stamps.isNotEmpty) e.stamps.join(' / '),
                        ...ndt,
                      ].join('  ·  '),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 11, color: kTextMut),
                    ),
                  if (compliance != null &&
                      WeldComplianceBadges.hasAny(compliance!))
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: WeldComplianceBadges(compliance: compliance!),
                    ),
                  if (issues.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Tooltip(
                        message: issues
                            .map((i) =>
                                i.text(en: AppLanguageController.isEnglish))
                            .join('\n'),
                        child: Text(
                          '${issues.first.text(en: AppLanguageController.isEnglish)}'
                          '${issues.length > 1 ? ' (+${issues.length - 1})' : ''}',
                          key: ValueKey('weld-issues-${e.id}'),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                              fontSize: 11,
                              color: kFail,
                              fontWeight: FontWeight.w700),
                        ),
                      ),
                    ),
                  if (e.displayNotes.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Text(e.displayNotes,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style:
                              const TextStyle(fontSize: 11, color: kTextSec)),
                    ),
                ],
              ),
            ),
            // 48 dp menu instead of a bare delete icon next to the tile.
            PopupMenuButton<_TileAction>(
              tooltip: context.tr(pl: 'Akcje spoiny', en: 'Weld actions'),
              icon: const Icon(Icons.more_vert, color: kTextSec),
              onSelected: onAction,
              itemBuilder: (_) => [
                if (!e.isDeleted) ...[
                  PopupMenuItem(
                      value: _TileAction.status,
                      child: Text(context.tr(
                          pl: 'Zmień status…', en: 'Change status…'))),
                  PopupMenuItem(
                      value: _TileAction.next,
                      child: Text(context.tr(
                          pl: 'Następna spoina (kopia)',
                          en: 'Next weld (copy)'))),
                  PopupMenuItem(
                      value: _TileAction.repair,
                      child: Text(context.tr(
                          pl: 'Naprawa R${e.nextRepairNumber}…',
                          en: 'Repair R${e.nextRepairNumber}…'))),
                ],
                PopupMenuItem(
                    value: _TileAction.history,
                    child: Text(context.tr(
                        pl: 'Historia zmian', en: 'Change history'))),
                if (e.isDeleted)
                  PopupMenuItem(
                      value: _TileAction.restore,
                      child: Text(context.tr(pl: 'Przywróć', en: 'Restore')))
                else
                  PopupMenuItem(
                      value: _TileAction.delete,
                      child: Text(context.tr(pl: 'Usuń…', en: 'Delete…'),
                          style: const TextStyle(color: kFail))),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

// ── Stat badge ────────────────────────────────────────────────────────────
class _StatBadge extends StatelessWidget {
  final String label;
  final String value;
  final Color color;
  const _StatBadge(this.label, this.value, this.color);
  @override
  Widget build(BuildContext context) => Container(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
          decoration: BoxDecoration(
            color: color.withValues(alpha: 0.1),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: color.withValues(alpha: 0.25)),
          ),
          child: Column(
            children: [
              Text(value,
                  style: TextStyle(
                      fontSize: 16, fontWeight: FontWeight.w800, color: color)),
              Text(label,
                  textAlign: TextAlign.center,
                  style: const TextStyle(fontSize: 11, color: kTextMut)),
            ],
          ),
      );
}
