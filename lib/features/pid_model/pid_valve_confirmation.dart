import 'package:flutter/material.dart';
import '../../i18n/app_language.dart';
import 'pid_info.dart';
import 'pid_legend_index.dart';

/// Review one legend assignment, leaving tag, DN and connectivity untouched.
class PidValveConfirmation extends StatefulWidget {
  const PidValveConfirmation({
    required this.info,
    required this.choice,
    required this.symbol,
    required this.save,
    super.key,
  });
  final PidInfo info;
  final LegendValveChoice choice;
  final Widget symbol;
  final Future<bool> Function(PidInfo) save;

  @override
  State<PidValveConfirmation> createState() => _ConfirmationState();
}

class _ConfirmationState extends State<PidValveConfirmation> {
  bool saving = false, conflict = false, failed = false;

  Future<void> submit() async {
    if (saving || conflict) return;
    setState(() {
      saving = true;
      failed = false;
    });
    try {
      final result = await widget.save(PidInfo.read({
        ...widget.info.toJson(),
        'legendCaption': widget.choice.original,
        'valveType': widget.choice.type.name,
      }));
      if (!mounted) return;
      if (result) {
        Navigator.of(context).pop();
        return;
      }
      setState(() => conflict = true);
    } catch (_) {
      if (mounted) setState(() => failed = true);
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final pl = context.language == AppLanguage.pl;
    String tr(String p, String e) => pl ? p : e;
    final info = widget.info, choice = widget.choice;
    final proposed = PidInfo(kind: PidKind.valve, valveType: choice.type);
    final replacing = info.displayedValve != ValveType.unknown &&
        info.displayedValve != choice.type;
    final catalogConflict =
        replacing && (info.sva != null || info.butterflyCatalog != null);
    final theme = Theme.of(context);
    return PopScope(
      canPop: !saving,
      child: AlertDialog(
        scrollable: true,
        constraints: const BoxConstraints(maxWidth: 480),
        insetPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 16),
        title: Text([
          tr('Typ z legendy', 'Type from legend'),
          if (info.tag.isNotEmpty) info.tag
        ].join(' · ')),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            widget.symbol,
            const SizedBox(height: 12),
            Text(choice.original),
            Text(proposed.noun(pl),
                style: theme.textTheme.titleLarge
                    ?.copyWith(color: theme.colorScheme.primary)),
            if (replacing)
              Text(
                  '${tr("Poprzedni typ", "Previous type")} · ${info.noun(pl)}'),
            const SizedBox(height: 12),
            if (!catalogConflict)
              Text(tr(
                  'Zmienisz tylko typ tego zaworu. Oznaczenie, DN i połączenia pozostaną bez zmian.',
                  'Only this valve type will change. Its tag, DN and connections stay unchanged.')),
            if (catalogConflict || failed || conflict)
              Text(
                  catalogConflict
                      ? tr(
                          'Typ nie pasuje do numeru katalogowego. Sprawdź go w „Popraw dane”.',
                          'The part number does not match this type. Check it in Edit details.')
                      : conflict
                          ? tr(
                              'Arkusz się zmienił. Otwórz go ponownie. Zmiany nie zapisano.',
                              'The sheet changed. Reopen it. No change was saved.')
                          : tr('Nie udało się zapisać typu. Spróbuj ponownie.',
                              'Could not save this type. Try again.'),
                  style: TextStyle(color: theme.colorScheme.error)),
            if (saving) const LinearProgressIndicator(),
          ],
        ),
        actions: [
          TextButton(
              onPressed: saving ? null : () => Navigator.of(context).pop(),
              child: Text(tr('Anuluj', 'Cancel'))),
          if (!catalogConflict && !conflict)
            FilledButton(
                key: const Key('legend-confirm-type'),
                onPressed: saving ? null : submit,
                child: Text(tr('Zapisz typ', 'Save type'))),
        ],
      ),
    );
  }
}
