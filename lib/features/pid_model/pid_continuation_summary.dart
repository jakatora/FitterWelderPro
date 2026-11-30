import 'package:flutter/material.dart';
import '../../i18n/app_language.dart';
import 'pid_engineering_data.dart';

class PidContinuationSummary extends StatelessWidget {
  const PidContinuationSummary(this.link,
      {super.key, this.showLocalNumber = true, this.onFind});
  final PidContinuation link;
  final bool showLocalNumber;
  final VoidCallback? onFind;
  @override
  Widget build(BuildContext context) {
    String tr(String p, String e) => context.tr(pl: p, en: e);
    final direction = switch (link.direction) {
      'in' => tr('Rurociąg wchodzi na arkusz', 'Pipe enters this sheet'),
      'out' => tr('Rurociąg wychodzi z arkusza', 'Pipe leaves this sheet'),
      _ => tr('Kontynuacja rurociągu', 'Pipe continuation')
    };
    final rows = [
      if (showLocalNumber && link.number.isNotEmpty)
        (
          tr('Przejście na tym arkuszu', 'Connector on this sheet'),
          link.number
        ),
      if (link.drawing.isNotEmpty)
        (tr('Arkusz odniesienia', 'Referenced sheet'), link.drawing),
      if (link.connector.isNotEmpty)
        (tr('Po drugiej stronie', 'Matching connector'), link.connector),
      if (link.objectId.isNotEmpty)
        (
          tr('Identyfikator drugiego przejścia', 'Referenced connector ID'),
          link.objectId
        ),
    ];
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(direction, style: Theme.of(context).textTheme.titleMedium),
      for (final row in rows)
        Padding(
            padding: const EdgeInsets.only(top: 5),
            child: Text.rich(TextSpan(children: [
              TextSpan(text: '${row.$1} · '),
              TextSpan(
                  text: row.$2,
                  style: const TextStyle(fontWeight: FontWeight.w600))
            ]))),
      if (!link.hasTarget)
        Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(tr('Projekt nie podaje drugiego końca przejścia.',
                'The project does not identify the other end.'))),
      if (link.hasTarget && onFind != null)
        Padding(
            padding: const EdgeInsets.only(top: 8),
            child: OutlinedButton.icon(
                onPressed: onFind,
                icon: const Icon(Icons.find_in_page_outlined),
                label: Text(tr('Znajdź drugi koniec', 'Find the other end'))))
    ]);
  }
}
