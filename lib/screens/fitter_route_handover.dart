/// UI przejścia Monter → Wycena / Dziennik spoin.
///
/// Ekrany Zeszytu ISO, Skanera ISO i Listy cięć wołają te same funkcje,
/// żeby komunikat, ochrona przed duplikatem i otwarcie wyceny / dziennika
/// były wszędzie takie same.
library;

import 'package:flutter/material.dart';
import 'package:uuid/uuid.dart';

import '../database/weld_quote_dao.dart';
import '../features/quotes/quote_edit_page.dart';
import '../i18n/app_language.dart';
import '../services/fitter_route_handover.dart';
import '../services/iso_scanner_ai.dart';
import '../services/quote_settings.dart';
import '../widgets/account_session_popup.dart';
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
  });

  final VoidCallback? onQuote;
  final VoidCallback? onJournal;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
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
          : 'Do wyceny przekazano ${saved.weldCount} spoin (${saved.jointCount} poz.). Ofertę PDF zapiszesz w zakładce Wynik.',
      saved.reused
          ? 'This route is already in quote ${saved.quote.number} (${saved.weldCount} welds). Save the PDF offer on the Result tab.'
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

Future<void> openCutJournalHandover(
  BuildContext context, {
  required String projectId,
}) async {
  try {
    final data = await loadCutProjectForHandover(projectId);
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
    final existing = await WeldJournalDao().listAll();
    if (!context.mounted) return;
    final plan = planJournalFromCut(
      data,
      existing: existing,
      newId: () => const Uuid().v4(),
    );
    await persistJournalPlan(plan);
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
      showFitterHandoverMessage(
        context,
        'Do dziennika spoin dodano ${plan.added} spoin'
            '${plan.skipped > 0 ? ', pominięto ${plan.skipped}' : ''}.',
        'Added ${plan.added} welds to the journal'
            '${plan.skipped > 0 ? ', skipped ${plan.skipped}' : ''}.',
      );
    }
    await Navigator.of(context).push(ownerBoundPageRoute<void>(
      builder: (_) => WeldJournalScreen(cutProjectId: projectId),
    ));
  } catch (_) {
    if (!context.mounted) return;
    showFitterHandoverMessage(
      context,
      'Nie udało się zapisać dziennika spoin. Spróbuj ponownie.',
      'Could not save the weld journal. Try again.',
    );
  }
}
