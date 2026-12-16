import 'package:flutter/material.dart';

import '../i18n/app_language.dart';
import '../services/scan_weld_numbers.dart';
import 'scan_photo_comparison.dart';
import 'workshop_app_bar.dart';

class ScanWeldNumberEditor extends StatefulWidget {
  const ScanWeldNumberEditor(
      {super.key,
      required this.group,
      required this.labels,
      required this.reserved,
      this.previous,
      this.path});

  final WeldNumberGroup group;
  final List<String> labels;
  final Set<String> reserved;
  final WeldNumbers? previous;
  final String? path;

  @override
  State<ScanWeldNumberEditor> createState() => _ScanWeldNumberEditorState();
}

class _ScanWeldNumberEditorState extends State<ScanWeldNumberEditor> {
  late final fields = [
    for (final (i, w) in widget.group.rows.indexed)
      TextEditingController(text: widget.previous?[i] ?? w.number)
  ];
  late final omitted = [
    for (final i in fields.asMap().keys)
      widget.previous != null && widget.previous![i] == null
  ];
  WeldNumbers get numbers => [
        for (final (i, field) in fields.indexed)
          omitted[i] ? null : field.text.trim()
      ];

  @override
  void dispose() {
    for (final field in fields) {
      field.dispose();
    }
    super.dispose();
  }

  String tr(String pl, String en) => context.tr(pl: pl, en: en);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final title = tr('Numery spoin', 'Weld numbers');
    final issue = widget.group.validate(numbers, widget.reserved);
    final hint = switch (issue) {
      NumberIssue.missing => tr(
          'Zostaw co najmniej jeden odczyt. Wpisz numer przy każdym zachowanym odczycie.',
          'Keep at least one reading. Enter a number for each reading you keep.'),
      NumberIssue.duplicate =>
        tr('Numery nadal się powtarzają.', 'Some numbers are repeated.'),
      NumberIssue.reserved => tr('Ten numer ma już inna spoina na arkuszu.',
          'Another weld on this sheet uses that number.'),
      NumberIssue.invalid => tr('Sprawdź znaki w numerze spoiny.',
          'Check the characters in the weld number.'),
      null => null,
    };
    final content =
        Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Text(tr(
          'Numer ${widget.group.mark} się powtarza. Porównaj numery z rysunkiem. Pomiń odczyt tylko wtedy, gdy dotyczy tej samej spoiny.',
          '${widget.group.mark} was read more than once. Check the drawing. Skip a reading only if it refers to the same weld.')),
      if (widget.previous != null)
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
              key: const Key('scan-reset-numbers'),
              onPressed: () => Navigator.pop(context, const <String?>[]),
              icon: const Icon(Icons.undo),
              label: Text(tr('Cofnij weryfikację', 'Undo review'))),
        ),
      for (final (i, field) in fields.indexed) ...[
        const Divider(height: 28),
        Text('${i + 1}. ${widget.labels[i]}',
            style: theme.textTheme.titleSmall),
        const SizedBox(height: 12),
        TextField(
            key: ValueKey('scan-number-$i'),
            controller: field,
            enabled: !omitted[i],
            enableSuggestions: false,
            autocorrect: false,
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(
                labelText: tr('Numer spoiny', 'Weld number'),
                border: const OutlineInputBorder())),
        CheckboxListTile(
            key: ValueKey('scan-omit-$i'),
            value: omitted[i],
            controlAffinity: ListTileControlAffinity.leading,
            contentPadding: EdgeInsets.zero,
            title: Text(tr('Pomiń odczyt', 'Skip reading')),
            onChanged: (v) => setState(() => omitted[i] = v ?? false)),
      ],
      if (hint != null)
        Text(hint,
            style: TextStyle(
                color: theme.colorScheme.error, fontWeight: FontWeight.w600)),
    ]);
    final actions = [
      TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(tr('Anuluj', 'Cancel'))),
      FilledButton(
          key: const Key('scan-apply-numbers'),
          onPressed:
              issue != null ? null : () => Navigator.pop(context, numbers),
          child: Text(tr('Potwierdź', 'Confirm')))
    ];
    if (widget.path != null) {
      return ScanPhotoComparison(
          path: widget.path, title: title, fields: content, actions: actions);
    }
    return Scaffold(
        appBar: workshopAppBar(context, title: Text(title)),
        body: SafeArea(
            child: SingleChildScrollView(
                padding: const EdgeInsets.all(16),
                child: Center(
                    child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 560),
                        child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              content,
                              const SizedBox(height: 12),
                              Wrap(
                                  alignment: WrapAlignment.end,
                                  spacing: 10,
                                  runSpacing: 6,
                                  children: actions)
                            ]))))));
  }
}
