import 'package:flutter/foundation.dart' show setEquals, mapEquals;
import 'package:flutter/material.dart';

import '../../domain/quotes/weld_quote.dart';
import '../../i18n/app_language.dart';
import '../../services/cut_quote_import.dart';
import '../../services/scan_quote_import.dart';
import '../../widgets/account_session_popup.dart';
import '../../widgets/local_record_scope.dart';
import 'quote_widgets.dart';

Set<(String, String)> _sources(WeldQuote quote) => {
      for (final j in quote.joints)
        if (j.cutOrigin case final origin?) (origin.projectId, origin.revision),
    };

Set<(String, String)> _scanSources(WeldQuote quote) => {
      for (final j in quote.joints)
        if (j.scanOrigin case final origin?) (origin.sheet, origin.revision),
    };

Set<String> _journalKeys(WeldQuote quote) => {
      for (final j in quote.joints)
        for (final row in j.journalRows) row.key,
    };

class _Review {
  final Map<String, String> journal;
  final Map<String, String> revisions;
  final bool failed;
  final Set<(String, String)> scans;
  const _Review(this.revisions, this.scans, this.journal, {this.failed = false});

  static Future<_Review> read(WeldQuote quote) async {
    final ids = _sources(quote).map((e) => e.$1).toSet();
    final sheets = _scanSources(quote).map((e) => e.$1).toSet();
    Map<String, String> cuts = {};
    Set<(String, String)> scans = {};
    bool failed = false;
    try {
      if (ids.isNotEmpty) cuts = await readCutRevisions(ids);
    } catch (_) {
      failed = true;
    }
    try {
      scans = await readScanPricingRevisions(sheets);
    } catch (_) {
      failed = true;
    }
    Map<String, String> journal = {};
    try {
      journal = await readJournalRevisions(_journalKeys(quote));
    } catch (_) {
      failed = true;
    }
    return _Review(cuts, scans, journal, failed: failed);
  }

  String? warning(BuildContext context, WeldQuote quote) {
    final changed = <String>{}, missing = <String>{};
    final staleScans = <String>{}, staleRows = <String>{};
    for (final j in quote.joints) {
      final page = j.sourcePageCaption(english: context.language == AppLanguage.en);
      String withPage(String label) => page == null ? label : '$label ($page)';
      final scan = j.scanOrigin;
      if (scan != null && !scans.contains((scan.sheet, scan.revision))) {
        staleScans.add(withPage(j.label.trim().isEmpty ? 'Ø${j.odMm} mm' : j.label.trim()));
      }
      for (final row in j.journalRows) {
        if (journal[row.key] != row.revision) staleRows.add(withPage(row.label));
      }
      final origin = j.cutOrigin;
      if (origin == null) continue;
      final latest = revisions[origin.projectId];
      if (latest == origin.revision) continue;
      final label = j.label.trim().isEmpty ? 'Ø${j.odMm} mm' : j.label.trim();
      (latest == null ? missing : changed).add(withPage(label));
    }
    if (changed.isEmpty && missing.isEmpty && staleScans.isEmpty && staleRows.isEmpty) {
      return null;
    }
    return [
      if (staleRows.isNotEmpty)
        context.tr(
            pl: 'Zmieniono wpisy w dzienniku lub nie można ich potwierdzić: ${staleRows.join(', ')}.',
            en: 'Journal entries changed or cannot be verified: ${staleRows.join(', ')}.'),
      if (staleScans.isNotEmpty)
        context.tr(
            pl: 'Zmieniono dane ISO lub nie można ich sprawdzić dla pozycji: ${staleScans.join(', ')}.',
            en: 'ISO data changed or cannot be verified for: ${staleScans.join(', ')}.'),
      if (changed.isNotEmpty)
        context.tr(
            pl: 'Zmieniono projekt CUT dla pozycji: ${changed.join(', ')}.',
            en: 'The CUT project changed for: ${changed.join(', ')}.'),
      if (missing.isNotEmpty)
        context.tr(
            pl: 'Nie można sprawdzić projektu CUT dla pozycji: ${missing.join(', ')}.',
            en: 'Cannot verify the CUT project for: ${missing.join(', ')}.'),
      context.tr(
          pl: staleRows.isEmpty
              ? 'Sprawdź wymiary i liczbę spoin. Kwoty pozostały bez zmian.'
              : 'Sprawdź zakres, wymiary, materiał i metodę. Kwoty pozostały bez zmian.',
          en: staleRows.isEmpty
              ? 'Review dimensions and weld counts. Amounts are unchanged.'
              : 'Check scope, dimensions, material and process. Amounts are unchanged.'),
    ].join(' ');
  }
}

/// Never use a previous screen check to approve a new export.
Future<bool> confirmQuoteCut(
    BuildContext context, WeldQuote quote, LocalRecordSession session) async {
  if (!quote.joints.any((j) => j.hasSource)) return true;
  final review = await _Review.read(quote);
  if (!context.mounted ||
      !session.isCurrent ||
      ModalRoute.of(context)?.isCurrent == false) {
    return false;
  }
  final warning = review.warning(context, quote);
  if (warning == null) return true;
  final ok = await showOwnerBoundDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
            key: const ValueKey('cut-export-warning'),
            scrollable: true,
            insetPadding:
                const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
            title: Text(context.tr(
                pl: 'Użyć zapisanej wyceny?', en: 'Use the saved quote?')),
            content: Text(warning),
            actions: [
              TextButton(
                  key: const ValueKey('cut-export-back'),
                  onPressed: () => Navigator.pop(d, false),
                  child: Text(context.tr(pl: 'Wróć', en: 'Go back'))),
              FilledButton(
                  key: const ValueKey('cut-export-continue'),
                  onPressed: () => Navigator.pop(d, true),
                  child: Text(
                      context.tr(pl: 'Użyj tej wyceny', en: 'Use this quote'))),
            ],
          ));
  if (ok != true || !context.mounted || !session.isCurrent) return false;
  final current = await _Review.read(quote);
  if (!context.mounted || !session.isCurrent) return false;
  if (current.failed != review.failed ||
      !setEquals(current.scans, review.scans) ||
      !mapEquals(current.journal, review.journal) ||
      !mapEquals(current.revisions, review.revisions)) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(context.tr(
      pl: 'Dane źródłowe zmieniły się podczas potwierdzania. Sprawdź wycenę ponownie.',
      en: 'Source data changed during confirmation. Review the quote again.',
    ))));
    return false;
  }
  return true;
}

class QuoteCutStatus extends StatefulWidget {
  final WeldQuote quote;
  const QuoteCutStatus(this.quote, {super.key});
  @override
  State<QuoteCutStatus> createState() => _QuoteCutStatusState();
}

class _QuoteCutStatusState extends State<QuoteCutStatus>
    with WidgetsBindingObserver {
  late Future<_Review> _review = _Review.read(widget.quote);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && mounted) {
      final next = _Review.read(widget.quote);
      setState(() {
        _review = next;
      });
    }
  }

  @override
  void didUpdateWidget(QuoteCutStatus oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!setEquals(_journalKeys(oldWidget.quote), _journalKeys(widget.quote)) ||
        !setEquals(_sources(oldWidget.quote), _sources(widget.quote)) ||
        !setEquals(_scanSources(oldWidget.quote), _scanSources(widget.quote))) {
      _review = _Review.read(widget.quote);
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<_Review>(
        future: _review,
        builder: (context, snapshot) {
          final warning = snapshot.data?.warning(context, widget.quote);
          // A zero-height leading child can be collected by ListView even
          // at scroll offset zero, detaching the resume observer.
          if (warning == null) return const SizedBox(height: 1);
          return QuoteNotice(
            key: const ValueKey('quote-cut-outdated'),
            adaptToDark: true,
            icon: Icons.warning_amber,
            text: warning,
          );
        },
      );
}
