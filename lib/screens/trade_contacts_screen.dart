import '../services/account_service.dart';
import '../widgets/trade_avatar.dart';
import 'package:flutter/material.dart';
import '../services/trade_contacts.dart';
import '../services/blocked_users.dart';
import '../widgets/workshop_app_bar.dart';
import '../widgets/workspace_body.dart';
import '../i18n/app_language.dart';

class TradeContactsScreen extends StatefulWidget {
  const TradeContactsScreen(
      {super.key, this.invitationsOnly = false, this.contactId, this.authorId});
  final bool invitationsOnly;
  final String? contactId;
  final String? authorId;
  @override
  State<TradeContactsScreen> createState() => _TradeContactsState();
}

class _TradeContactsState extends State<TradeContactsScreen> {
  List<TradeContact> contacts = [];
  bool loading = true, failed = false;
  final busy = <String>{};
  int request = 0;
  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load() async {
    final current = ++request;
    setState(() {
      loading = true;
      failed = false;
    });
    try {
      await BlockedUsers.instance.load();
      final rows = await TradeContacts.load();
      if (mounted && request == current) {
        setState(() => contacts = rows
            .where((c) => !BlockedUsers.instance.isBlockedAny([c.authorId]))
            .toList());
      }
    } catch (_) {
      if (mounted && request == current) setState(() => failed = true);
    } finally {
      if (mounted && request == current) setState(() => loading = false);
    }
  }

  Future<void> change(TradeContact c, String action) async {
    if (!busy.add(c.id)) return;
    setState(() {});
    try {
      if (action == 'remove') {
        final ok = await showDialog<bool>(
            context: context,
            builder: (ctx) => AlertDialog(
                    title: Text(context.tr(
                        pl: 'Usunąć ten kontakt?', en: 'Remove this contact?')),
                    content: Text(c.name),
                    actions: [
                      TextButton(
                          onPressed: () => Navigator.pop(ctx, false),
                          child: Text(
                              MaterialLocalizations.of(ctx).cancelButtonLabel)),
                      FilledButton(
                          onPressed: () => Navigator.pop(ctx, true),
                          child: Text(context.tr(pl: 'Usuń', en: 'Remove')))
                    ]));
        if (ok != true || !mounted) return;
      }
      if (action == 'cancel' || action == 'remove') {
        await TradeContacts.remove(c.id);
      } else {
        await TradeContacts.reply(c.id, action == 'accept');
      }
      if (mounted) await load();
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(context.tr(
                pl: 'Nie potwierdzono zmiany. Spróbuj ponownie.',
                en: 'Change not confirmed. Try again.'))));
      }
    } finally {
      if (mounted) setState(() => busy.remove(c.id));
    }
  }

  @override
  Widget build(BuildContext context) {
    final tr = context.tr, theme = Theme.of(context);
    final specific = widget.authorId != null || widget.contactId != null;
    final visible = contacts.where((c) =>
        (!widget.invitationsOnly || !c.accepted) &&
        (widget.contactId == null || c.id == widget.contactId) &&
        (widget.authorId == null || c.authorId == widget.authorId));
    final groups = [
      (
        tr(pl: 'Otrzymane zaproszenia', en: 'Received invitations'),
        visible.where((c) => !c.accepted && !c.outgoing)
      ),
      (tr(pl: 'Kontakty', en: 'Contacts'), visible.where((c) => c.accepted)),
      (
        tr(pl: 'Wysłane zaproszenia', en: 'Sent invitations'),
        visible.where((c) => !c.accepted && c.outgoing)
      )
    ];
    return Scaffold(
        appBar: workshopAppBar(context,
            title: Text(specific
                ? tr(pl: 'Kontakt', en: 'Contact')
                : widget.invitationsOnly
                    ? tr(pl: 'Zaproszenia', en: 'Invitations')
                    : tr(pl: 'Moje kontakty', en: 'My contacts'))),
        body: WorkspaceBody(
            maxWidth: 720,
            child: RefreshIndicator(
                onRefresh: load,
                child: ListView(
                    physics: const AlwaysScrollableScrollPhysics(),
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
                    children: [
                      if (loading) const LinearProgressIndicator(),
                      if (failed)
                        ListTile(
                            title: Text(tr(
                                pl: 'Nie udało się odświeżyć kontaktów.',
                                en: 'Could not refresh contacts.')),
                            trailing: IconButton(
                                tooltip: tr(pl: 'Ponów', en: 'Retry'),
                                icon: const Icon(Icons.refresh),
                                onPressed: load)),
                      if (!failed && !loading && visible.isEmpty)
                        Padding(
                            padding: const EdgeInsets.symmetric(vertical: 32),
                            child: Column(children: [
                              Icon(Icons.people_outline,
                                  size: 42, color: theme.colorScheme.primary),
                              const SizedBox(height: 12),
                              Text(
                                  specific
                                      ? tr(
                                          pl: 'Kontakt niedostępny',
                                          en: 'Contact unavailable')
                                      : widget.invitationsOnly
                                          ? tr(
                                              pl: 'Brak zaproszeń',
                                              en: 'No invitations')
                                          : tr(
                                              pl: 'Nie masz jeszcze kontaktów',
                                              en: 'No contacts yet'),
                                  style: theme.textTheme.titleMedium),
                              const SizedBox(height: 6),
                              Text(
                                  specific
                                      ? tr(
                                          pl:
                                              'Zaproszenie lub kontakt nie jest już aktywny.',
                                          en:
                                              'This invitation or connection is no longer active.')
                                      : tr(
                                          pl: 'Otwórz profil autora na tablicy i wybierz „Zaproś do kontaktów”.',
                                          en: 'Open an author’s profile on the board and choose “Invite to contacts”.'),
                                  textAlign: TextAlign.center)
                            ])),
                      for (final group in groups)
                        if (group.$2.isNotEmpty) ...[
                          Padding(
                              padding: const EdgeInsets.symmetric(vertical: 12),
                              child: Text(group.$1,
                                  style: theme.textTheme.titleMedium)),
                          for (final c in group.$2)
                            Card(
                                child: Padding(
                                    padding: const EdgeInsets.all(14),
                                    child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Row(children: [
                                            TradeAvatar(c.name),
                                            const SizedBox(width: 12),
                                            Expanded(
                                                child: Column(
                                                    crossAxisAlignment:
                                                        CrossAxisAlignment
                                                            .start,
                                                    children: [
                                                  Text(c.name,
                                                      style: theme.textTheme
                                                          .titleMedium),
                                                  if (c.profession.isNotEmpty)
                                                    Text(c.profession)
                                                ])),
                                            if (c.accepted)
                                              PopupMenuButton<String>(
                                                  enabled: !busy.contains(c.id),
                                                  onSelected: (v) =>
                                                      change(c, v),
                                                  itemBuilder: (_) => [
                                                        PopupMenuItem(
                                                            value: 'remove',
                                                            child: Text(tr(
                                                                pl: 'Usuń kontakt',
                                                                en: 'Remove contact')))
                                                      ])
                                          ]),
                                          if (!c.accepted)
                                            Padding(
                                                padding: const EdgeInsets.only(
                                                    top: 10),
                                                child: Wrap(
                                                    spacing: 8,
                                                    runSpacing: 4,
                                                    children: [
                                                      if (!c.outgoing)
                                                        FilledButton(
                                                            onPressed: busy
                                                                    .contains(
                                                                        c.id)
                                                                ? null
                                                                : () => change(
                                                                    c,
                                                                    'accept'),
                                                            child: Text(tr(
                                                                pl: 'Akceptuj',
                                                                en: 'Accept'))),
                                                      OutlinedButton(
                                                          onPressed: busy
                                                                  .contains(
                                                                      c.id)
                                                              ? null
                                                              : () => change(
                                                                  c,
                                                                  c.outgoing
                                                                      ? 'cancel'
                                                                      : 'decline'),
                                                          child: Text(c.outgoing
                                                              ? tr(
                                                                  pl:
                                                                      'Wycofaj zaproszenie',
                                                                  en:
                                                                      'Cancel invitation')
                                                              : tr(
                                                                  pl: 'Odrzuć',
                                                                  en: 'Decline')))
                                                    ]))
                                        ])))
                        ]
                    ]))));
  }
}

class AuthorContactButton extends StatefulWidget {
  const AuthorContactButton(
      {super.key,
      required this.postId,
      required this.authorId,
      required this.ensureAccount});
  final int postId;
  final String authorId;
  final Future<bool> Function() ensureAccount;
  @override
  State<AuthorContactButton> createState() => _AuthorContactState();
}

class _AuthorContactState extends State<AuthorContactButton> {
  late Future<TradeContact?> relationship;
  bool busy = false;
  final account = AccountService.instance;
  late int revision;

  @override
  void initState() {
    super.initState();
    revision = account.sessionRevision;
    account.addListener(identityChanged);
    relationship = lookup();
  }

  @override
  void dispose() {
    account.removeListener(identityChanged);
    super.dispose();
  }

  void identityChanged() {
    if (revision == account.sessionRevision) return;
    revision = account.sessionRevision;
    setState(() {
      busy = false;
      relationship = lookup();
    });
  }

  Future<TradeContact?> lookup() async {
    if (account.account == null) return null;
    return (await TradeContacts.load())
        .where((c) => c.authorId == widget.authorId)
        .firstOrNull;
  }

  Future<void> change(TradeContact? contact) async {
    if (busy || !await widget.ensureAccount() || !mounted) return;
    final session = revision;
    setState(() => busy = true);
    try {
      if (contact == null) {
        await TradeContacts.invite(widget.postId);
      } else {
        await TradeContacts.reply(contact.id, true);
      }
    } catch (_) {
      if (mounted && session == revision) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(context.tr(
                pl: 'Nie udało się potwierdzić zaproszenia.',
                en: 'Could not confirm the invitation.'))));
      }
    } finally {
      if (mounted && session == revision) {
        setState(() {
          busy = false;
          relationship = lookup();
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final tr = context.tr;
    return FutureBuilder<TradeContact?>(
        future: relationship,
        builder: (context, snap) {
          if (snap.hasError) {
            return OutlinedButton.icon(
                onPressed: () => setState(() => relationship = lookup()),
                icon: const Icon(Icons.refresh),
                label: Text(tr(
                    pl: 'Ponów odczyt kontaktu', en: 'Retry contact status')));
          }
          final row = snap.data;
          final done = row != null && (row.accepted || row.outgoing);
          final label = row == null
              ? tr(pl: 'Zaproś do kontaktów', en: 'Invite to contacts')
              : row.accepted
                  ? tr(pl: 'W kontaktach', en: 'In contacts')
                  : row.outgoing
                      ? tr(pl: 'Zaproszenie wysłane', en: 'Invitation sent')
                      : tr(pl: 'Przyjmij zaproszenie', en: 'Accept invitation');
          if (done) {
            return Chip(
                avatar:
                    Icon(row.accepted ? Icons.check : Icons.schedule, size: 18),
                label: Text(label));
          }
          return OutlinedButton.icon(
              onPressed: busy || snap.connectionState != ConnectionState.done
                  ? null
                  : () => change(row),
              icon: const Icon(Icons.person_add_alt),
              label: Text(label));
        });
  }
}
