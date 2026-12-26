import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../i18n/app_language.dart';
import '../services/cut_handover.dart';
import '../widgets/account_session_popup.dart';
import '../widgets/local_record_scope.dart';
import '../widgets/workshop_app_bar.dart';
import '../widgets/scan_import_notice.dart';
import '../widgets/workspace_body.dart';
import 'cut_list_summary_screen.dart';
import 'project_components_screen.dart';
import 'weld_journal_screen.dart' show WeldJournalScreen;

class CutHandoverScreen extends StatelessWidget {
  const CutHandoverScreen({super.key, required this.projectId});
  final String projectId;
  @override
  Widget build(BuildContext context) => LocalRecordScope(
        restartOnAccountChange: false,
        builder: (_, session) =>
            _Review(key: ValueKey(projectId), id: projectId, session: session),
      );
}

class _Review extends StatefulWidget {
  const _Review({super.key, required this.id, required this.session});
  final String id;
  final LocalRecordSession session;
  @override
  State<_Review> createState() => _ReviewState();
}

class _ReviewState extends State<_Review> {
  CutHandover? data;
  bool busy = true;
  final expanded = <int>{};
  bool get active => mounted && widget.session.isCurrent;
  @override
  void initState() {
    super.initState();
    _read();
  }

  void _message(String pl, String en) {
    if (!active || ModalRoute.of(context)?.isCurrent != true) return;
    ScaffoldMessenger.of(context)
      ..removeCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(context.tr(pl: pl, en: en))));
  }

  Future<void> _read({bool copy = false}) async {
    if (!active) return;
    if (!busy) setState(() => busy = true);
    final old = data;
    final en = copy && context.language == AppLanguage.en;
    try {
      final owner = await widget.session.captureOwner();
      final fresh = await CutHandover.load(widget.id, owner);
      if (!active) return;
      setState(() => data = fresh);
      if (!mounted || !copy || ModalRoute.of(context)?.isCurrent != true) {
        return;
      }
      if (old == null ||
          old.snapshot(en) != fresh.snapshot(en) ||
          en != (context.language == AppLanguage.en)) {
        _message('Dane się zmieniły. Sprawdź podsumowanie przed skopiowaniem.',
            'Data changed. Check the updated summary before copying.');
        return;
      }
      try {
        owner.requireCurrent();
        await Clipboard.setData(ClipboardData(text: fresh.report(en)));
        _message('Skopiowano zestawienie bez nazw i danych osobowych.',
            'Copied totals without names or personal data.');
      } catch (_) {
        _message('Nie udało się skopiować. Spróbuj ponownie.',
            'Could not copy. Try again.');
      }
    } catch (_) {
      if (active) setState(() => data = null);
    } finally {
      if (active) setState(() => busy = false);
    }
  }

  Future<void> _open(int index) async {
    if (!active || busy) return;
    await Navigator.of(context).push(ownerBoundPageRoute<void>(
      builder: (_) => switch (index) {
        0 => CutListSummaryScreen(projectId: widget.id),
        1 => ProjectComponentsScreen(projectId: widget.id),
        _ => WeldJournalScreen(cutProjectId: widget.id),
      },
    ));
    if (active) await _read();
  }

  @override
  Widget build(BuildContext context) {
    final review = data;
    final en = context.language == AppLanguage.en;
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final project = review?.project;
    final sections = review?.sections(en);
    return Scaffold(
        appBar: workshopAppBar(context,
            feedbackId: 'cut_list',
            title: Text(context.tr(pl: 'Stan prac', en: 'Work summary')),
            actions: [
              IconButton(
                  tooltip: context.tr(pl: 'Odśwież', en: 'Refresh'),
                  onPressed: busy ? null : () => _read(),
                  icon: const Icon(Icons.refresh))
            ]),
        body: SafeArea(
            child: WorkspaceBody(
                maxWidth: 720,
                child: review == null || sections == null || project == null
                    ? Center(
                        child: busy
                            ? const CircularProgressIndicator()
                            : SingleChildScrollView(
                                padding: const EdgeInsets.all(24),
                                child: Column(children: [
                                  Text(
                                      context.tr(
                                          pl: 'Nie udało się odczytać danych projektu.',
                                          en: 'Could not load project data.'),
                                      textAlign: TextAlign.center),
                                  const SizedBox(height: 12),
                                  FilledButton(
                                      onPressed: () => _read(),
                                      child: Text(context.tr(
                                          pl: 'Spróbuj ponownie',
                                          en: 'Retry'))),
                                ])))
                    : ListView(
                        padding: const EdgeInsets.fromLTRB(14, 12, 14, 24),
                        children: [
                            Text(
                                [
                                  'CUT',
                                  project.name,
                                  project.lineNo,
                                  project.identity.isoWithRev(english: en)
                                ]
                                    .whereType<String>()
                                    .where((s) => s.trim().isNotEmpty)
                                    .join(' · '),
                                style: text.titleMedium
                                    ?.copyWith(fontWeight: FontWeight.w700)),
                            const SizedBox(height: 4),
                            if (project.scanOmissions case final skipped?) ...[
                              ScanImportNotice(omissions: skipped),
                              const SizedBox(height: 8),
                            ],
                            Text(CutHandover.notice(en),
                                style: text.bodyMedium
                                    ?.copyWith(color: scheme.onSurfaceVariant)),
                            const SizedBox(height: 10),
                            for (final (i, section) in sections.indexed)
                              _card(context, section, i,
                                  canOpen: i != 0 || review.pieces > 0),
                            const SizedBox(height: 4),
                            FilledButton.icon(
                                key: const ValueKey('cut-copy-totals'),
                                onPressed:
                                    busy ? null : () => _read(copy: true),
                                icon: const Icon(Icons.copy_outlined),
                                label: Text(
                                    context.tr(
                                        pl: 'Kopiuj podsumowanie',
                                        en: 'Copy summary'),
                                    textAlign: TextAlign.center)),
                            const SizedBox(height: 8),
                            Text(
                                context.tr(
                                    pl:
                                        'Do schowka trafią tylko liczby i opisy kategorii.',
                                    en:
                                        'Only totals and category labels go to the clipboard.'),
                                textAlign: TextAlign.center,
                                style: text.bodySmall
                                    ?.copyWith(color: scheme.onSurfaceVariant)),
                          ]))));
  }

  Widget _card(BuildContext context, ReviewSection section, int i,
      {required bool canOpen}) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final open = expanded.contains(i);
    final icon = const [
      Icons.content_cut,
      Icons.inventory_2_outlined,
      Icons.assignment_outlined,
      Icons.manage_search
    ][i];
    final accent = section.alert ? scheme.error : scheme.primary;
    final list = section.details;
    return Container(
        key: ValueKey('review-card-$i'),
        margin: const EdgeInsets.only(bottom: 10),
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 4),
        decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            color: scheme.surface,
            border: Border.all(
                color: section.alert ? scheme.error : scheme.outlineVariant)),
        child:
            Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            Icon(icon, size: 22, color: accent),
            const SizedBox(width: 10),
            Expanded(
                child: Text(section.title,
                    style: text.titleMedium
                        ?.copyWith(fontWeight: FontWeight.w700))),
          ]),
          const SizedBox(height: 6),
          // Keep the last count next to its status on narrow screens.
          Text(
              section.summary.contains(' · ')
                  ? section.summary.replaceFirstMapped(
                      RegExp(r' (\d+)$'), (m) => '\u00a0${m[1]}')
                  : section.summary,
              style: text.bodyLarge?.copyWith(
                  color: scheme.onSurface, fontWeight: FontWeight.w600)),
          if (open && list.isNotEmpty) ...[
            const Divider(height: 20),
            if (section.hint != null)
              Text(section.hint!, style: text.labelLarge),
            for (final line in list)
              Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(line,
                      style: line.contains('NOK ·')
                          ? TextStyle(
                              color: scheme.error, fontWeight: FontWeight.w700)
                          : null)),
          ],
          Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                if (list.isNotEmpty)
                  TextButton.icon(
                      key: ValueKey('review-details-$i'),
                      onPressed: () => setState(() {
                            if (!expanded.add(i)) expanded.remove(i);
                          }),
                      icon: Icon(open ? Icons.expand_less : Icons.expand_more),
                      label: Text(open
                          ? context.tr(pl: 'Zwiń', en: 'Collapse')
                          : context.tr(
                              pl: 'Szczegóły (${list.length})',
                              en: 'Details (${list.length})'))),
                if (canOpen)
                  TextButton.icon(
                      key: ValueKey('review-open-$i'),
                      icon: const Icon(Icons.arrow_forward, size: 18),
                      onPressed: busy ? null : () => _open(i),
                      label: Text(section.link)),
              ]),
        ]));
  }
}
