import '../widgets/workshop_app_bar.dart';
import 'package:flutter/material.dart';

import '../widgets/workspace_body.dart';
import '../i18n/app_language.dart';
import '../legal/legal_texts.dart';

/// Wyświetla regulamin albo politykę prywatności — treść jest wbudowana, więc
/// otwiera się bez Internetu, także wtedy gdy monter stoi w hali bez zasięgu.
class LegalScreen extends StatelessWidget {
  final LegalDocument Function(BuildContext) document;

  const LegalScreen({super.key, required this.document});

  static Route<void> route(LegalDocument Function(BuildContext) doc) =>
      MaterialPageRoute(builder: (_) => LegalScreen(document: doc));

  @override
  Widget build(BuildContext context) {
    final doc = document(context);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Scaffold(
      appBar: workshopAppBar(context,title: Text(doc.title)),
      body: WorkspaceBody(
        maxWidth: 744,
        child: SelectionArea(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(20, 20, 20, 40),
            children: [
              Row(
                children: [
                  Icon(Icons.calendar_today_outlined, size: 16, color: colors.onSurfaceVariant),
                  const SizedBox(width: 8),
                  Flexible(child: Text(context.tr(
                    pl: 'Aktualizacja: $kLegalUpdated',
                    en: 'Last updated: $kLegalUpdated',
                  ), style: theme.textTheme.labelLarge?.copyWith(color: colors.onSurfaceVariant))),
                ],
              ),
              const SizedBox(height: 16),
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(18),
                  child: Text(doc.intro, style: theme.textTheme.bodyLarge?.copyWith(height: 1.55)),
                ),
              ),
              for (final section in doc.sections) ...[
                const SizedBox(height: 24),
                Semantics(
                  header: true,
                  child: Text(section.heading, style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
                ),
                const SizedBox(height: 8),
                Text(section.body, style: theme.textTheme.bodyMedium?.copyWith(fontSize: 15, height: 1.55, color: colors.onSurfaceVariant)),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
