/// UI przejścia Monter → Wycena / Dziennik spoin.
///
/// Ekrany Zeszytu ISO, Skanera ISO i Listy cięć wołają te same funkcje,
/// żeby komunikat, ochrona przed duplikatem i otwarcie wyceny / dziennika
/// były wszędzie takie same.
library;

import 'package:flutter/material.dart';
import 'package:uuid/uuid.dart';

import '../database/local_record_owner.dart';
import '../database/weld_quote_dao.dart';
import '../features/quotes/quote_edit_page.dart';
import '../i18n/app_language.dart';
import '../services/cut_quote_import.dart';
import '../services/fitter_route_handover.dart';
import '../services/iso_scanner_ai.dart';
import '../services/quote_settings.dart';
import '../widgets/account_session_popup.dart';
import '../widgets/scan_import_notice.dart';
import 'weld_journal_screen.dart';

void showFitterHandoverMessage(BuildContext context, String pl, String en) {
  if (!context.mounted) return;
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(
      persist: false,
      content: Text(context.tr(pl: pl, en: en)),
      duration: const Duration(seconds: 5),
    ));
}

/// Pasek „Do wyceny” / „Do dziennika spoin”.
class FitterHandoverBar extends StatelessWidget {
  const FitterHandoverBar({
    super.key,
    required this.onQuote,
    required this.onJournal,
    this.enabled = true,
    this.iconsOnly = false,
  });

  final bool iconsOnly;
  final VoidCallback? onQuote;
  final VoidCallback? onJournal;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    if (iconsOnly) {
      return Row(mainAxisSize: MainAxisSize.min, children: [
        IconButton.filledTonal(
          key: const ValueKey('fitter-to-quote'),
          onPressed: enabled ? onQuote : null,
          tooltip: context.tr(pl: 'Do wyceny', en: 'To quote'),
          icon: const Icon(Icons.request_quote_outlined),
        ),
        IconButton.filledTonal(
          key: const ValueKey('fitter-to-journal'),
          onPressed: enabled ? onJournal : null,
          tooltip: context.tr(pl: 'Do dziennika spoin', en: 'To weld journal'),
          icon: const Icon(Icons.menu_book_outlined),
        ),
      ]);
    }
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        FilledButton.tonalIcon(
          key: const ValueKey('fitter-to-quote'),
          onPressed: enabled ? onQuote : null,
          icon: const Icon(Icons.request_quote_outlined, size: 18),
          label: Text(context.tr(pl: 'Do wyceny', en: 'To quote')),
        ),
        FilledButton.tonalIcon(
          key: const ValueKey('fitter-to-journal'),
          onPressed: enabled ? onJournal : null,
          icon: const Icon(Icons.menu_book_outlined, size: 18),
          label: Text(context.tr(pl: 'Do dziennika spoin', en: 'To weld journal')),
        ),
      ],
    );
  }
}

Future<bool> _confirmScope(BuildContext context, CutImportProject data,
    {required bool journal}) async {
  final skipped = data.project.scanOmissions;
  if (skipped == null) return true;
  final count = data.segments.length;
  final approved = await showOwnerBoundDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      scrollable: true,
      title: Text(ctx.tr(pl: 'Sprawdź zakres', en: 'Check the scope')),
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          ScanImportNotice(omissions: skipped),
          const SizedBox(height: 12),
          Text(ctx.tr(
            pl: 'Aktualna liczba odcinków: $count. Sprawdź połączenia na rysunku. '
                'Uwzględnię tylko spoiny z bieżącej listy.',
            en: 'Runs currently listed: $count. Check the connections on the drawing. '
                'Only welds from the current list will be considered.',
          )),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx, false),
          child: Text(ctx.tr(pl: 'Wróć', en: 'Go back')),
        ),
        FilledButton(
          key: const ValueKey('cut-confirm-scope'),
          onPressed: () => Navigator.pop(ctx, true),
          child: Text(journal
              ? ctx.tr(pl: 'Do dziennika', en: 'To journal')
              : ctx.tr(pl: 'Do wyceny', en: 'To quote')),
        ),
      ],
    ),
  );
  if (approved != true || !context.mounted) return false;
  final stamp = await readCutPreviewStamp(data.project.id);
  if (!context.mounted) return false;
  if (stamp == cutPreviewStamp(data)) return true;
  showFitterHandoverMessage(
    context,
    'Lista cięć się zmieniła. Sprawdź ją ponownie.',
    'The cut list changed. Review it again.',
  );
  return false;
}

Future<void> openCutQuoteHandover(
  BuildContext context, {
  required String projectId,
}) async {
  final english = context.language == AppLanguage.en;
  try {
    final data = await loadCutProjectForHandover(projectId);
    if (!context.mounted) return;
    if (data == null || data.readError) {
      showFitterHandoverMessage(
        context,
        'Nie udało się odczytać listy cięć. Nic nie przekazano.',
        'Could not read the cut list. Nothing was transferred.',
      );
      return;
    }
    if (data.segments.isEmpty) {
      showFitterHandoverMessage(
        context,
        'Lista cięć jest pusta — nie ma czego przekazać do wyceny.',
        'The cut list is empty — there is nothing to send to the quote.',
      );
      return;
    }
    if (!await _confirmScope(context, data, journal: false) || !context.mounted) {
      return;
    }
    final settings = await const QuoteSettingsStore().load();
    if (!context.mounted) return;
    final existing = await WeldQuoteDao().listAll();
    if (!context.mounted) return;
    final draft = quoteHandoverFromCut(
      data,
      settings: settings,
      english: english,
      existingQuotes: existing,
    );
    if (draft == null) {
      showFitterHandoverMessage(
        context,
        'Nie da się policzyć spoin z tej listy. Sprawdź wymiary i szczelinę.',
        'Welds cannot be calculated from this list. Check dimensions and gap.',
      );
      return;
    }
    if (draft.isEmpty) {
      showFitterHandoverMessage(
        context,
        'Brak spoin z wymiarami do wyceny (pominięto ${draft.skippedCount}).',
        'No sized welds for the quote (${draft.skippedCount} skipped).',
      );
      return;
    }
    final saved = await persistQuoteHandover(draft);
    if (!context.mounted || saved == null) return;
    showFitterHandoverMessage(
      context,
      saved.reused
          ? 'Ta trasa jest już w wycenie ${saved.quote.number} (${saved.weldCount} spoin). Ofertę PDF zapiszesz w zakładce Wynik.'
          : 'Do wyceny przekazano ${saved.weldCount} spoin (${saved.jointCount} poz.). '
              '${saved.skippedCount == 0 ? 'Ofertę PDF zapiszesz w zakładce Wynik.' : 'Do sprawdzenia poza wyceną: ${saved.skippedCount}.'}',
      saved.reused
          ? 'This route is already in quote ${saved.quote.number} (${saved.weldCount} welds). Save the PDF offer on the Result tab.'
          : 'Transferred ${saved.weldCount} welds to the quote. '
              '${saved.skippedCount == 0 ? 'Save the PDF offer on the Result tab.' : 'Excluded items to review: ${saved.skippedCount}.'}',
    );
    await Navigator.of(context).push(ownerBoundPageRoute<void>(
      builder: (_) => QuoteEditPage(
        quote: saved.quote,
        settings: settings,
        initialTab: 1,
        isNew: false,
      ),
    ));
  } catch (_) {
    if (!context.mounted) return;
    showFitterHandoverMessage(
      context,
      'Nie udało się otworzyć wyceny. Spróbuj ponownie.',
      'Could not open the quote. Try again.',
    );
  }
}

Future<void> openScanQuoteHandover(
  BuildContext context, {
  required AiScanResult scan,
  String? fallbackName,
  String? scanRef,
}) async {
  try {
    final settings = await const QuoteSettingsStore().load();
    if (!context.mounted) return;
    final existing = await WeldQuoteDao().listAll();
    if (!context.mounted) return;
    final draft = quoteHandoverFromScan(
      scan,
      settings: settings,
      fallbackName: fallbackName,
      scanRef: scanRef,
      existingQuotes: existing,
    );
    if (draft == null) {
      showFitterHandoverMessage(
        context,
        'Nie da się policzyć spoin z tego skanu. Sprawdź wymiary na rysunku.',
        'Welds cannot be calculated from this scan. Check the drawing sizes.',
      );
      return;
    }
    if (draft.isEmpty) {
      showFitterHandoverMessage(
        context,
        draft.skippedCount == 0
            ? 'Skan nie zawiera spoin do wyceny.'
            : 'Brak spoin z wymiarami do wyceny (pominięto ${draft.skippedCount}).',
        draft.skippedCount == 0
            ? 'The scan has no welds for the quote.'
            : 'No sized welds for the quote (${draft.skippedCount} skipped).',
      );
      return;
    }
    final saved = await persistQuoteHandover(draft);
    if (!context.mounted || saved == null) return;
    showFitterHandoverMessage(
      context,
      saved.reused
          ? 'Ten skan jest już w wycenie ${saved.quote.number} (${saved.weldCount} spoin). Ofertę PDF zapiszesz w zakładce Wynik.'
          : 'Do wyceny przekazano ${saved.weldCount} spoin (${saved.jointCount} poz.). Ofertę PDF zapiszesz w zakładce Wynik.',
      saved.reused
          ? 'This scan is already in quote ${saved.quote.number} (${saved.weldCount} welds). Save the PDF offer on the Result tab.'
          : 'Transferred ${saved.weldCount} welds (${saved.jointCount} items) to the quote. Save the PDF offer on the Result tab.',
    );
    await Navigator.of(context).push(ownerBoundPageRoute<void>(
      builder: (_) => QuoteEditPage(
        quote: saved.quote,
        settings: settings,
        initialTab: 1,
        isNew: false,
      ),
    ));
  } catch (_) {
    if (!context.mounted) return;
    showFitterHandoverMessage(
      context,
      'Nie udało się otworzyć wyceny. Spróbuj ponownie.',
      'Could not open the quote. Try again.',
    );
  }
}

// Keep the selection while the fitter inspects the existing journal.
Future<Set<String>?> _reviewOlderWelds(
    BuildContext context, FitterJournalPlan plan) {
  final selected = <String>{};
  final numbers = plan.unknownOrigins
      .take(3)
      .map((e) => e.weldNo.trim().isEmpty ? '—' : e.weldNo.trim())
      .join(', ');
  final more = plan.unknownOrigins.length - 3;
  final older = more > 0 ? '$numbers (+$more)' : numbers;
  return showOwnerBoundBottomSheet<Set<String>>(
    context: context,
    isScrollControlled: true,
    builder: (ctx) => StatefulBuilder(builder: (ctx, refresh) {
      final theme = Theme.of(ctx);
      final colors = theme.colorScheme;
      return SafeArea(
        top: false,
        child: ConstrainedBox(
          constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(ctx).height * .9, maxWidth: 560),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Flexible(
                child: ListView.builder(
                  shrinkWrap: true,
                  padding: const EdgeInsets.fromLTRB(16, 20, 16, 8),
                  itemCount: plan.candidates.length + 1,
                  itemBuilder: (context, index) {
                    if (index == 0) {
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                              ctx.tr(
                                  pl: 'Starsze spoiny',
                                  en: 'Review older welds'),
                              style: theme.textTheme.titleLarge),
                          const SizedBox(height: 8),
                          Text(ctx.tr(
                            pl: 'Spoiny $older nie mają lokalizacji. Sprawdź, czy dotyczą tych połączeń.',
                            en: 'The locations of $older are unknown. These welds may already cover the connections below.',
                          )),
                          TextButton.icon(
                            key: const ValueKey('cut-review-journal'),
                            onPressed: () => Navigator.of(ctx).push(
                              ownerBoundPageRoute<void>(
                                builder: (_) => WeldJournalScreen(
                                  cutProjectId: plan.candidates.first.projectId,
                                ),
                              ),
                            ),
                            icon:
                                const Icon(Icons.menu_book_outlined, size: 20),
                            label: Text(ctx.tr(
                                pl: 'Otwórz dziennik', en: 'Open journal')),
                          ),
                          const Divider(),
                          const SizedBox(height: 6),
                          Text(
                              ctx.tr(
                                pl: 'Zaznacz tylko brakujące spoiny',
                                en: 'Select only missing welds',
                              ),
                              style: theme.textTheme.titleMedium),
                          const SizedBox(height: 8),
                        ],
                      );
                    }
                    final e = plan.candidates[index - 1];
                    final checked = selected.contains(e.id);
                    return Padding(
                      padding: const EdgeInsets.only(bottom: 6),
                      child: Material(
                        type: MaterialType.transparency,
                        child: CheckboxListTile(
                          key: ValueKey('cut-review-${e.cutSlot}'),
                          value: checked,
                          controlAffinity: ListTileControlAffinity.leading,
                          contentPadding:
                              const EdgeInsets.symmetric(horizontal: 8),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14),
                            side: BorderSide(
                                color: checked
                                    ? colors.primary
                                    : colors.outlineVariant),
                          ),
                          title: Text(
                              e.cutLocation(english: plan.english) ?? e.notes),
                          subtitle:
                              Text('${e.weldNo}  ·  Ø ${e.od} × ${e.t} mm'),
                          onChanged: (value) => refresh(() {
                            if (value == true) {
                              selected.add(e.id);
                            } else {
                              selected.remove(e.id);
                            }
                          }),
                        ),
                      ),
                    );
                  },
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    FilledButton(
                      key: const ValueKey('cut-review-add'),
                      onPressed: selected.isEmpty
                          ? null
                          : () => Navigator.pop(ctx, selected),
                      child: Text(
                          ctx.tr(
                            pl: 'Dodaj wybrane (${selected.length})',
                            en: 'Add selected (${selected.length})',
                          ),
                          textAlign: TextAlign.center),
                    ),
                    TextButton(
                      key: const ValueKey('cut-review-cancel'),
                      onPressed: () => Navigator.pop(ctx),
                      child: Text(ctx.tr(pl: 'Anuluj', en: 'Cancel')),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      );
    }),
  );
}

String _addedWeldsPl(int count) {
  if (count == 1) return '1 spoinę';
  final few = count % 10 >= 2 &&
      count % 10 <= 4 &&
      (count % 100 < 12 || count % 100 > 14);
  return '$count ${few ? 'spoiny' : 'spoin'}';
}

Future<void> openCutJournalHandover(
  BuildContext context, {
  required String projectId,
}) async {
  try {
    final owner = await LocalRecordOwner.capture();
    final data = await loadCutProjectForHandover(projectId);
    owner.requireCurrent();
    if (!context.mounted) return;
    if (data == null || data.readError) {
      showFitterHandoverMessage(
        context,
        'Nie udało się odczytać listy cięć. Nic nie zapisano w dzienniku.',
        'Could not read the cut list. Nothing was written to the journal.',
      );
      return;
    }
    if (data.segments.isEmpty) {
      showFitterHandoverMessage(
        context,
        'Lista cięć jest pusta — nie ma spoin do dziennika.',
        'The cut list is empty — there are no welds for the journal.',
      );
      return;
    }
    if (!await _confirmScope(context, data, journal: true) ||
        !context.mounted) {
      return;
    }
    owner.requireCurrent();
    final existing = await WeldJournalDao().listAll();
    owner.requireCurrent();
    if (!context.mounted) return;
    var plan = planJournalFromCut(
      data,
      english: context.language == AppLanguage.en,
      existing: existing,
      newId: () => const Uuid().v4(),
    );
    if (plan.requiresReview) {
      final selected = await _reviewOlderWelds(context, plan);
      if (!context.mounted || selected == null) return;
      owner.requireCurrent();
      plan = plan.selectMissing(selected);
    }
    await persistJournalPlan(plan, expectedOwner: owner);
    owner.requireCurrent();
    if (!context.mounted) return;
    if (plan.added == 0 && plan.skippedDuplicates > 0) {
      showFitterHandoverMessage(
        context,
        'Dziennik już ma spoiny z tej trasy (pominięto ${plan.skippedDuplicates}).',
        'The journal already has welds from this route (${plan.skippedDuplicates} skipped).',
      );
    } else if (plan.added == 0) {
      showFitterHandoverMessage(
        context,
        'Brak spoin z wymiarami do dziennika (pominięto ${plan.skippedIncomplete}).',
        'No sized welds for the journal (${plan.skippedIncomplete} skipped).',
      );
      return;
    } else {
      final numbers = plan.added <= 3
          ? ' (${plan.toInsert.map((e) => e.weldNo).join(', ')})'
          : '';
      final incomplete = plan.skippedIncomplete;
      showFitterHandoverMessage(
        context,
        'Do dziennika spoin dodano ${_addedWeldsPl(plan.added)}$numbers.'
            '${incomplete > 0 ? ' Pominięto niepotwierdzone połączenia ($incomplete).' : ''}',
        'Added ${plan.added} ${plan.added == 1 ? 'weld' : 'welds'} to the journal$numbers.'
            '${incomplete > 0 ? ' Unverified connections skipped ($incomplete).' : ''}',
      );
    }
    await Navigator.of(context).push(ownerBoundPageRoute<void>(
      builder: (_) => WeldJournalScreen(cutProjectId: projectId),
    ));
  } on CutJournalChanged {
    if (!context.mounted) return;
    showFitterHandoverMessage(
      context,
      'Lista cięć lub dziennik się zmieniły. Sprawdź, czy spoiny są już wpisane.',
      'The cut list or journal changed. Check whether the welds are already listed.',
    );
  } catch (_) {
    if (!context.mounted) return;
    showFitterHandoverMessage(
      context,
      'Nie udało się zapisać dziennika spoin. Spróbuj ponownie.',
      'Could not save the weld journal. Try again.',
    );
  }
}
