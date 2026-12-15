/// Recording a repair (R1, R2, …) of a weld.
library;

import 'package:flutter/material.dart';
import 'journal_session_view.dart';
import 'wj_ui.dart' show pickJournalDate;

import '../../domain/weld_journal/weld_dates.dart';
import '../../i18n/app_language.dart';
import '../../theme/app_theme.dart';

/// Result of [showWeldRepairDialog].
class WeldRepairInput {
  final String date;
  final String reason;
  const WeldRepairInput(this.date, this.reason);
}

/// Asks for the repair date and cause. [nextLabel] is `R1`, `R2`, …
/// Returns null when cancelled.
Future<WeldRepairInput?> showWeldRepairDialog(
  BuildContext context, {
  required String weldNo,
  required String nextLabel,
  required int repairsSoFar,
  required String earliestDate,
}) =>
    showJournalDialog<WeldRepairInput>(
      context: context,
      builder: (_) => _WeldRepairDialog(
        weldNo: weldNo,
        nextLabel: nextLabel,
        repairsSoFar: repairsSoFar,
        earliestDate: earliestDate,
      ),
    );

class _WeldRepairDialog extends StatefulWidget {
  final String weldNo;
  final String nextLabel;
  final int repairsSoFar;
  final String earliestDate;
  const _WeldRepairDialog({
    required this.weldNo,
    required this.nextLabel,
    required this.repairsSoFar,
    required this.earliestDate,
  });

  @override
  State<_WeldRepairDialog> createState() => _WeldRepairDialogState();
}

class _WeldRepairDialogState extends State<_WeldRepairDialog> {
  final _date = TextEditingController(text: isoDate(DateTime.now()));
  final _reason = TextEditingController();
  String? _dateError;

  @override
  void dispose() {
    _date.dispose();
    _reason.dispose();
    super.dispose();
  }

  final _dateKey = GlobalKey();

  Future<void> _pickDate() async {
    final picked = await pickJournalDate(context, _date.text,
        earliestDate: widget.earliestDate);
    if (!mounted || picked == null) return;
    _date.text = isoDate(picked);
    setState(() => _dateError = null);
  }

  void _submit() {
    FocusScope.of(context).unfocus();
    final d = normalizeWeldDate(_date.text);
    final earliest = widget.earliestDate;
    if (d == null || (d.isNotEmpty && d.compareTo(earliest) < 0)) {
      setState(() {
        _dateError = d == null
            ? context.tr(
                pl: 'Podaj poprawną datę, np. 20.09.2026.',
                en: 'Enter a valid date, e.g. 2026-09-20.')
            : context.tr(
                pl: 'Najwcześniejsza data naprawy to $earliest.',
                en: 'The earliest repair date is $earliest.');
      });
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final field = _dateKey.currentContext;
        if (field != null) Scrollable.ensureVisible(field, alignment: 0.3);
      });
      return;
    }
    Navigator.pop(context, WeldRepairInput(d, _reason.text.trim()));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return AlertDialog(
      scrollable: true,
      title: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            context.tr(
              pl: 'Naprawa ${widget.nextLabel}',
              en: 'Repair ${widget.nextLabel}',
            ),
            style: theme.textTheme.titleLarge,
          ),
          Text(widget.weldNo, style: theme.textTheme.titleSmall),
        ],
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            context.tr(
              pl: 'Spoina wróci do statusu „Oczekuje” na ponowne badanie. '
                  'Wyniki NDT, odbiór, numer wykresu PWHT i twardość przejdą do historii.',
              en: 'The weld returns to Pending for re-examination. '
                  'NDT results, acceptance, PWHT chart number and hardness move to history.',
            ),
            style: theme.textTheme.bodyMedium?.copyWith(color: colors.onSurfaceVariant),
          ),
          if (widget.repairsSoFar >= 2) ...[
            const SizedBox(height: 8),
            Text(
              context.tr(
                pl: 'Sprawdź dopuszczalną liczbę napraw w dokumentacji projektu.',
                en: 'Check the permitted repair count in the project documents.',
              ),
              style: theme.textTheme.labelLarge?.copyWith(color: colors.error),
            ),
          ],
          const SizedBox(height: 16),
          TextField(
            key: _dateKey,
            controller: _date,
            textInputAction: TextInputAction.next,
            onChanged: (_) {
              if (_dateError != null) setState(() => _dateError = null);
            },
            decoration: InputDecoration(
              labelText: context.tr(pl: 'Data naprawy', en: 'Repair date'),
              suffixIcon: IconButton(
                tooltip: context.tr(pl: 'Wybierz datę naprawy', en: 'Pick repair date'),
                icon: const Icon(Icons.calendar_today_outlined),
                onPressed: _pickDate,
              ),
              errorText: _dateError,
              errorMaxLines: 5,
            ),
          ),
          const SizedBox(height: 14),
          TextField(
            controller: _reason,
            minLines: 2,
            maxLines: 4,
            textCapitalization: TextCapitalization.sentences,
            decoration: InputDecoration(
              labelText: context.tr(pl: 'Przyczyna / wada', en: 'Cause / defect'),
              hintText: context.tr(pl: 'np. porowatość', en: 'e.g. porosity'),
            ),
          ),
        ],
      ),
      actions: [
        TextButton(
          style: TextButton.styleFrom(
              minimumSize: const Size(kMinTapTarget, kMinTapTarget)),
          onPressed: () => Navigator.pop(context),
          child: Text(context.tr(pl: 'Anuluj', en: 'Cancel')),
        ),
        FilledButton(
          style: FilledButton.styleFrom(
              minimumSize: const Size(kMinTapTarget, kMinTapTarget)),
          onPressed: _submit,
          child: Text(context.tr(
              pl: 'Zapisz ${widget.nextLabel}',
              en: 'Save ${widget.nextLabel}')),
        ),
      ],
    );
  }
}
