import 'package:flutter/material.dart';
import '../i18n/app_language.dart';
import '../services/account_service.dart';
import '../services/blocked_users.dart';
import '../services/trade_contacts.dart';
import '../widgets/trade_avatar.dart';
import '../widgets/workshop_app_bar.dart';
import '../widgets/workspace_body.dart';

class FollowAuthorButton extends StatelessWidget {
  const FollowAuthorButton(
      {super.key,
      required this.authorId,
      required this.postId,
      required this.ensureAccount});
  final String authorId;
  final int postId;
  final Future<bool> Function() ensureAccount;

  @override
  Widget build(BuildContext context) => _FollowingView(
      authorId: authorId, postId: postId, ensureAccount: ensureAccount);
}

class TradeFollowingScreen extends StatelessWidget {
  const TradeFollowingScreen({super.key});

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: workshopAppBar(context,
            title: Text(context.tr(pl: 'Obserwowani', en: 'Following'))),
        body: const WorkspaceBody(maxWidth: 720, child: _FollowingView()),
      );
}

class _FollowingView extends StatefulWidget {
  const _FollowingView({this.authorId, this.postId, this.ensureAccount});
  final String? authorId;
  final int? postId;
  final Future<bool> Function()? ensureAccount;

  @override
  State<_FollowingView> createState() => _FollowingState();
}

class _FollowingState extends State<_FollowingView> {
  final account = AccountService.instance;
  late int revision;
  int request = 0;
  bool busy = false, loading = false, failed = false;
  List<FollowedAuthor> people = [];

  @override
  void initState() {
    super.initState();
    revision = account.sessionRevision;
    account.addListener(identityChanged);
    load();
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
      people = [];
      busy = false;
    });
    load();
  }

  Future<void> load() async {
    final current = ++request;
    setState(() {
      loading = account.account != null;
      failed = false;
    });
    if (!loading) return;
    try {
      await BlockedUsers.instance.load();
      final rows = await TradeContacts.following();
      if (mounted && request == current) {
        setState(() => people = rows
            .where((a) => !BlockedUsers.instance.isBlockedAny([a.authorId]))
            .toList());
      }
    } catch (_) {
      if (mounted && current == request) setState(() => failed = true);
    } finally {
      if (mounted && current == request) setState(() => loading = false);
    }
  }

  Future<void> change(FollowedAuthor? person) async {
    if (busy) return;
    if (account.account == null) {
      final ensure = widget.ensureAccount;
      if (ensure == null || !await ensure() || !mounted) return;
    }
    final session = revision;
    setState(() => busy = true);
    try {
      if (person != null) {
        await TradeContacts.unfollow(person.id);
      } else {
        await TradeContacts.follow(widget.postId!);
      }
      if (mounted && session == revision) await load();
    } catch (_) {
      if (mounted && session == revision) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(context.tr(
                pl: 'Nie udało się zmienić obserwowania. Spróbuj ponownie.',
                en: 'Could not update following. Try again.'))));
      }
    } finally {
      if (mounted && session == revision) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final tr = context.tr;
    final retry = OutlinedButton.icon(
        onPressed: load,
        icon: const Icon(Icons.refresh),
        label: Text(tr(pl: 'Ponów odczyt', en: 'Retry')));
    if (widget.postId != null) {
      if (failed) return retry;
      final person =
          people.where((p) => p.authorId == widget.authorId).firstOrNull;
      return FilledButton.icon(
          onPressed: busy || loading ? null : () => change(person),
          icon: Icon(person == null ? Icons.add : Icons.check),
          label: Text(person == null
              ? tr(pl: 'Obserwuj', en: 'Follow')
              : tr(pl: 'Przestań obserwować', en: 'Unfollow')));
    }
    return RefreshIndicator(
        onRefresh: load,
        child: ListView(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.all(16),
            children: [
              if (loading) const LinearProgressIndicator(),
              if (failed)
                ListTile(
                    title: Text(tr(
                        pl: 'Nie udało się pobrać listy.',
                        en: 'Could not load following.')),
                    trailing: retry),
              if (!loading && !failed && people.isEmpty)
                Text(tr(
                    pl: 'Jeszcze nikogo nie obserwujesz.',
                    en: 'You aren’t following anyone yet.')),
              for (final person in people)
                Card(
                    child: ListTile(
                  leading: TradeAvatar(person.name),
                  title: Text(person.name),
                  subtitle: person.profession.isEmpty
                      ? null
                      : Text(person.profession),
                  trailing: IconButton(
                      tooltip: tr(pl: 'Przestań obserwować', en: 'Unfollow'),
                      icon: const Icon(Icons.person_remove_outlined),
                      onPressed: busy ? null : () => change(person)),
                )),
            ]));
  }
}
