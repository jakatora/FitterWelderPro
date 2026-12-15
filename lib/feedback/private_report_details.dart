import 'package:flutter/material.dart';
import '../i18n/app_language.dart';
import 'feedback_signal.dart';
import 'redact.dart';

/// Builds editable text only. Nothing here is enqueued, shared or sent.
class PrivateReportDetails extends StatefulWidget {
  const PrivateReportDetails({
    super.key,
    required this.original,
    required this.prefix,
    required this.problem,
    required this.parameters,
  });

  final String original;
  final String prefix;
  final bool problem;
  final List<String> parameters;

  @override
  State<PrivateReportDetails> createState() => _DetailsState();
}

class _DetailsState extends State<PrivateReportDetails> {
  final fields = List.generate(3, (_) => TextEditingController());
  final selected = <String>{};

  @override
  void dispose() {
    for (final c in fields) {
      c.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final tr = context.tr;
    final theme = Theme.of(context);
    final labels = [
      tr(pl: 'Dane i jednostki', en: 'Inputs and units'),
      tr(pl: 'Wynik w aplikacji', en: 'App result'),
      tr(pl: 'Oczekiwany wynik', en: 'Expected result'),
    ];
    final options = [
      if (!widget.problem) tr(pl: 'Brakuje narzędzia', en: 'Missing tool'),
      ...widget.parameters,
    ].where((option) => !widget.original.split('\n').contains(option)).toList();
    final parts = [
      if (widget.original.isNotEmpty) widget.original,
      for (final option in options)
        if (selected.contains(option)) option,
      for (int i = 0; i < fields.length; i++)
        if (fields[i].text.trim().isNotEmpty)
          '${labels[i]}: ${fields[i].text.trim()}',
    ];
    final body = parts.join('\n');
    final raw = widget.prefix + body;
    final overflow = raw.length - kFeedbackTextMax;
    final preview = prepareFeedbackText(raw);
    final changed = body != widget.original;
    return AlertDialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 16),
      constraints: const BoxConstraints(maxWidth: 520),
      scrollable: true,
      title: Text(tr(pl: 'Szczegóły zgłoszenia', en: 'Report details')),
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(tr(
              pl: 'Wybierz tylko potrzebne dane. Pomiń nazwy klientów i numery projektów.',
              en: 'Choose only relevant details. Leave out client names and project IDs.')),
          for (final option in options)
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
              title: Text(option),
              value: selected.contains(option),
              onChanged: (v) => setState(() {
                if (v == true) {
                  selected.add(option);
                } else {
                  selected.remove(option);
                }
              }),
            ),
          for (int i = 0; i < fields.length; i++)
            if (widget.problem || i != 1)
              Padding(
                  padding: const EdgeInsets.only(top: 14),
                  child: TextField(
                    key: Key('report-param-$i'),
                    controller: fields[i],
                    textInputAction: TextInputAction.next,
                    maxLines: 2,
                    minLines: 1,
                    onChanged: (_) => setState(() {}),
                    decoration: InputDecoration(
                        labelText: labels[i],
                        alignLabelWithHint: true,
                        hintText: ['DN 100, 1500 mm', '1348 mm', '1196 mm'][i]),
                  )),
          const SizedBox(height: 16),
          Text(tr(pl: 'Podgląd treści', en: 'Message preview'),
              style: theme.textTheme.titleSmall),
          const SizedBox(height: 6),
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
                color: theme.colorScheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(12)),
            child: Text(
                overflow > 0
                    ? tr(
                        pl: 'Skróć tekst o $overflow znaków.',
                        en: 'Shorten the message by $overflow characters.')
                    : body.isEmpty
                        ? tr(
                            pl: 'Tu pojawi się treść zgłoszenia.',
                            en: 'Your report will appear here.')
                        : preview,
                key: const Key('report-preview'),
                style: TextStyle(
                    color: overflow > 0
                        ? theme.colorScheme.error
                        : theme.colorScheme.onSurface)),
          ),
          const SizedBox(height: 8),
          Text(
              tr(
                  pl: 'Po dodaniu możesz edytować tekst. Zdjęcia i pliki nie zostaną dołączone.',
                  en: 'You can edit the text after adding it. No photos or files will be attached.'),
              style: theme.textTheme.bodySmall),
        ],
      ),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(tr(pl: 'Wróć', en: 'Back'))),
        FilledButton(
            key: const Key('report-apply'),
            onPressed: changed && overflow <= 0
                ? () => Navigator.pop(context, prepareFeedbackText(body))
                : null,
            child: Text(tr(pl: 'Dodaj do treści', en: 'Add to message'),
                textAlign: TextAlign.center)),
      ],
    );
  }
}
