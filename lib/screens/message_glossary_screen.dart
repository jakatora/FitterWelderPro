import 'dart:async';
import 'package:flutter/material.dart';
import '../data/welding_glossary.dart';
import '../domain/glossary/glossary.dart';
import '../features/glossary/glossary_page.dart';
import '../i18n/app_language.dart';
import '../services/account_service.dart';
import '../services/blocked_users.dart';
import '../services/chat_service.dart';
import '../widgets/workshop_app_bar.dart';
import '../widgets/workspace_body.dart';

/// The source is never used as a search history entry, route name or network payload.
Future<void> showMessageGlossary(BuildContext context, ChatMessage message,
    {ValueNotifier<bool>? unavailable}) async {
  final account = AccountService.instance;
  final revision = account.sessionRevision;
  if (message.text.trim().isEmpty || _hidden(message)) return;
  await Navigator.push<void>(
      context,
      MaterialPageRoute(
          builder: (_) => _MessageGlossary(
              message: message,
              account: account,
              revision: revision,
              unavailable: unavailable)));
}

bool _hidden(ChatMessage message) =>
    BlockedUsers.instance.isBlockedAny([message.deviceId, message.authorId]) ||
    ReportedMessages.instance.isReported(message.id);

class _MessageGlossary extends StatefulWidget {
  const _MessageGlossary(
      {required this.message,
      required this.account,
      required this.revision,
      this.unavailable});
  final ValueNotifier<bool>? unavailable;
  final ChatMessage message;
  final AccountService account;
  final int revision;
  @override
  State<_MessageGlossary> createState() => _MessageGlossaryState();
}

class _MessageGlossaryState extends State<_MessageGlossary> {
  late final StreamSubscription<List<BlockedUser>> blocks;
  late final StreamSubscription<int> reports;
  late final matches = weldingGlossaryIndex.recognize(widget.message.text);
  GlossaryLang? selected;
  bool unavailable = false;

  bool get hidden =>
      unavailable ||
      widget.unavailable?.value == true ||
      widget.revision != widget.account.sessionRevision ||
      !identical(widget.account, AccountService.instance) ||
      _hidden(widget.message);

  @override
  void initState() {
    super.initState();
    widget.account.addListener(check);
    widget.unavailable?.addListener(check);
    blocks = BlockedUsers.instance.changes.listen((_) => check());
    reports = ReportedMessages.instance.reports.listen((_) => check());
  }

  void check() {
    if (mounted && hidden && !unavailable) setState(() => unavailable = true);
  }

  @override
  void dispose() {
    widget.account.removeListener(check);
    widget.unavailable?.removeListener(check);
    blocks.cancel();
    reports.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final tr = context.tr;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final pl = context.language == AppLanguage.pl;
    final title = tr(pl: 'Słownik wiadomości', en: 'Message glossary');
    if (hidden) {
      return Scaffold(
          appBar: workshopAppBar(context, title: Text(title)),
          body: Center(
              child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Text(tr(
                      pl: 'Wiadomość jest niedostępna.',
                      en: 'Message unavailable.')))));
    }
    final lang = selected ?? (pl ? GlossaryLang.pl : GlossaryLang.en);
    return Scaffold(
        appBar: workshopAppBar(context, title: Text(title)),
        body: SafeArea(
            child: WorkspaceBody(
                maxWidth: 680,
                child: ListView(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
                    children: [
                      SelectableText(widget.message.text,
                          style: theme.textTheme.bodyLarge),
                      const SizedBox(height: 12),
                      Text(
                          tr(
                              pl:
                                  'Tłumaczenie rozpoznanych haseł i zwrotów bez wysyłania tekstu.',
                              en:
                                  'Recognized terms and phrases are translated on this device.'),
                          style: theme.textTheme.bodyMedium
                              ?.copyWith(color: colors.onSurfaceVariant)),
                      const SizedBox(height: 16),
                      if (matches.isEmpty) ...[
                        Text(
                            tr(
                                pl: 'Brak dokładnego dopasowania. Spróbuj wyszukać pojedyncze słowo w słowniku.',
                                en: 'No exact match. Try looking up a single word in the glossary.'),
                            style: theme.textTheme.titleMedium),
                      ] else ...[
                        Text(
                            pl
                                ? 'Tłumaczenie na język ${lang.namePl}'
                                : 'Translation into ${lang.nameEn}',
                            style: theme.textTheme.titleMedium),
                        const SizedBox(height: 4),
                        Wrap(spacing: 6, runSpacing: 4, children: [
                          for (final l in GlossaryLang.values)
                            ChoiceChip(
                                key: ValueKey('message-lang-${l.name}'),
                                label: Text(l.code),
                                labelPadding:
                                    const EdgeInsets.symmetric(horizontal: 3),
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 5, vertical: 6),
                                tooltip: pl ? l.namePl : l.nameEn,
                                showCheckmark: false,
                                selected: lang == l,
                                onSelected: (_) =>
                                    setState(() => selected = l)),
                        ]),
                        const SizedBox(height: 8),
                        for (final item in matches)
                          Card(
                              margin: const EdgeInsets.only(bottom: 10),
                              child: Padding(
                                  padding: const EdgeInsets.all(14),
                                  child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        if (normalizeGlossary(item.source) !=
                                                normalizeGlossary(
                                                    widget.message.text) &&
                                            normalizeGlossary(item.source) !=
                                                normalizeGlossary(
                                                    item.term.text(lang))) ...[
                                          Text(item.source,
                                              style: theme.textTheme.bodyMedium
                                                  ?.copyWith(
                                                      color: colors
                                                          .onSurfaceVariant)),
                                          const SizedBox(height: 4),
                                        ],
                                        SelectableText(item.term.text(lang),
                                            key: ValueKey(
                                                'term-${item.term.id}'),
                                            style: theme.textTheme.titleMedium
                                                ?.copyWith(
                                                    color: colors.primary,
                                                    fontWeight:
                                                        FontWeight.bold)),
                                        if ((pl
                                                ? item.term.defPl
                                                : item.term.defEn)
                                            case final String definition) ...[
                                          const SizedBox(height: 6),
                                          Text(definition,
                                              style:
                                                  theme.textTheme.bodyMedium),
                                        ],
                                      ]))),
                      ],
                      const SizedBox(height: 8),
                      OutlinedButton.icon(
                          onPressed: () => Navigator.push<void>(
                              context,
                              MaterialPageRoute(
                                  builder: (_) => const GlossaryPage())),
                          icon: const Icon(Icons.menu_book_outlined),
                          label: Text(tr(
                              pl: 'Otwórz pełny słownik',
                              en: 'Open full glossary'))),
                    ]))));
  }
}
