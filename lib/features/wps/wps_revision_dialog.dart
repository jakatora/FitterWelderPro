import 'package:flutter/material.dart';
import '../../domain/wps/wps_record.dart';
import '../../i18n/app_language.dart';
import '../../widgets/account_session_popup.dart';
import '../../widgets/field_caption.dart';
import '../../widgets/workshop_form_dialog.dart';

Future<String?> askWpsRevision(
  BuildContext context,
  String current, {
  required Iterable<WpsRecord> used,
  required String number,
  bool suggest = true,
  String? typed,
}) {
  final taken = {
    for (final w in used)
      if (w.wpsNo.trim().toUpperCase() == number.trim().toUpperCase())
        w.revision.trim().toUpperCase(),
    current.trim().toUpperCase(),
  };
  final candidate = typed != null &&
          typed.trim().isNotEmpty &&
          typed.trim().toUpperCase() != current.trim().toUpperCase()
      ? typed.trim()
      : suggest
          ? _nextRevision(current)
          : '';
  var revision = taken.contains(candidate.toUpperCase()) ? '' : candidate;
  String? error;
  return showOwnerBoundDialog<String>(
    context: context,
    builder: (ctx) => StatefulBuilder(builder: (ctx, update) {
      void save() {
        final value = revision.trim();
        if (value.isEmpty || taken.contains(value.toUpperCase())) {
          update(() => error = value.isEmpty
              ? ctx.tr(
                  pl: 'Podaj rewizję z dokumentu.',
                  en: 'Enter the document revision.')
              : ctx.tr(
                  pl: 'Ta rewizja już istnieje.',
                  en: 'This revision already exists.'));
          return;
        }
        Navigator.pop(ctx, value);
      }

      return WorkshopFormDialog(
        key: const ValueKey('wps-revision-dialog'),
        title: ctx.tr(pl: 'Nowa rewizja WPS', en: 'New WPS revision'),
        cancelLabel: ctx.tr(pl: 'Anuluj', en: 'Cancel'),
        submitLabel: ctx.tr(pl: 'Zapisz', en: 'Save'),
        onClose: () => Navigator.pop(ctx),
        onSubmit: save,
        error: error,
        maxWidth: 480,
        child: SingleChildScrollView(
            child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(number, style: Theme.of(ctx).textTheme.titleSmall),
            const SizedBox(height: 8),
            Text(ctx.tr(
                pl: 'Wpisz oznaczenie z dokumentu. Poprzednia rewizja pozostanie w bibliotece.',
                en: 'Use the revision on the document. The previous revision will stay in the library.')),
            const SizedBox(height: 16),
            FieldCaption(
              label: ctx.tr(pl: 'Rewizja', en: 'Revision'),
              builder: (fieldLabel, _) => TextFormField(
                key: const ValueKey('wps-new-revision'),
                initialValue: revision,
                autofocus: true,
                onChanged: (value) {
                  revision = value;
                  if (error != null) update(() => error = null);
                },
                onFieldSubmitted: (_) => save(),
                decoration: InputDecoration(labelText: fieldLabel),
              ),
            ),
          ],
        )),
      );
    }),
  );
}

/// „B” → „C”, „2” → „3”, pusta → „A”; inaczej bez zmian.
String _nextRevision(String rev) {
  final r = rev.trim();
  if (r.isEmpty) return 'A';
  final n = BigInt.tryParse(r);
  if (n != null) return (n + BigInt.one).toString().padLeft(r.length, '0');
  if (r.length == 1 && RegExp(r'[A-Ya-y]').hasMatch(r)) {
    return String.fromCharCode(r.codeUnitAt(0) + 1).toUpperCase();
  }
  return r;
}
