import 'dart:async';
import '../services/community_push.dart';
import '../services/account_service.dart';
import '../utils/community_time.dart';
import 'package:flutter/material.dart';
import '../services/community_activity.dart';
import '../services/blocked_users.dart';
import '../widgets/workshop_app_bar.dart';
import '../widgets/workspace_body.dart';
import '../i18n/app_language.dart';
import 'trade_contacts_screen.dart';

const _kinds = {
  'invite': (
    Icons.person_add_alt,
    'Zaproszenia do kontaktów',
    'Contact invitations'
  ),
  'accepted': (
    Icons.how_to_reg_outlined,
    'Przyjęte zaproszenia',
    'Accepted invitations'
  ),
  'comment': (
    Icons.chat_bubble_outline,
    'Komentarze do moich wpisów',
    'Comments on my posts'
  ),
  'like': (
    Icons.favorite_outline,
    'Polubienia moich wpisów',
    'Likes on my posts'
  ),
  'published': (
    Icons.check_circle_outline,
    'Potwierdzenia publikacji',
    'Post confirmations'
  ),
  'contact_post': (
    Icons.article_outlined,
    'Wpisy kontaktów i obserwowanych osób',
    'Posts from contacts and people I follow'
  ),
};

String _action(BuildContext c, ActivityItem item) {
  final tr = c.tr, name = item.name;
  return switch (item.kind) {
    'invite' => tr(
        pl: '$name wysyła zaproszenie do kontaktów',
        en: 'Contact invitation from $name'),
    'accepted' => tr(
        pl: '$name przyjmuje Twoje zaproszenie',
        en: '$name accepted your invitation'),
    'comment' =>
      tr(pl: '$name komentuje Twój wpis', en: '$name commented on your post'),
    'like' => tr(pl: '$name lubi Twój wpis', en: '$name liked your post'),
    'published' =>
      tr(pl: 'Twój wpis jest na tablicy', en: 'Your post is on the board'),
    _ => tr(pl: '$name publikuje nowy wpis', en: 'New post from $name'),
  };
}

// Each bottom tab owns a Navigator. Its top route can still be current
// while the whole tab is hidden by the root IndexedStack.
bool activityRouteActive(BuildContext context) =>
    ModalRoute.isCurrentOf(context) == true &&
    // The route's own tickers can still be paused during the reverse
    // transition from a thread. Check the tab above its Navigator instead.
    TickerMode.getValuesNotifier(Navigator.of(context).context).value.enabled;

class CommunityActivityScreen extends StatefulWidget {
  const CommunityActivityScreen(
      {super.key, required this.openPost, this.initialActivityId});
  final int? initialActivityId;
  final Future<void> Function(int) openPost;
  @override
  State<CommunityActivityScreen> createState() => _ActivityState();
}

// Loaded notifications, filters and settings belong to the session that
// opened this route. Never reuse them under a new login.
abstract class _SessionPage<T extends StatefulWidget> extends State<T> {
  final _account = AccountService.instance;
  late final int _revision;

  bool get sessionCurrent => mounted && _account.sessionRevision == _revision;

  @override
  void initState() {
    super.initState();
    _revision = _account.sessionRevision;
    _account.addListener(_identityChanged);
  }

  void _identityChanged() {
    if (mounted && !sessionCurrent) setState(() {});
  }

  @override
  void dispose() {
    _account.removeListener(_identityChanged);
    super.dispose();
  }

  Widget sessionChanged() => Scaffold(
        appBar: workshopAppBar(context,
            title: Text(context.tr(pl: 'Powiadomienia', en: 'Notifications'))),
        body: Center(
            child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(
              context.tr(
                  pl: 'Sesja się zmieniła. Otwórz powiadomienia ponownie z tablicy.',
                  en: 'Your session changed. Reopen notifications from the board.'),
              textAlign: TextAlign.center),
        )),
      );
}

class _ActivityState extends _SessionPage<CommunityActivityScreen> {
  List<ActivityItem> items = [];
  final read = <int>{};
  bool busy = true, failed = false, opening = false;
  bool unreadOnly = false, marking = false, failedOlder = false;
  int? next, unreadCount, through;
  int request = 0, openAttempt = 0;
  late int? pendingActivityId = widget.initialActivityId;

  bool visible(ActivityItem item) => !item.hiddenOnDevice;
  late final StreamSubscription<List<BlockedUser>> _blocks;
  late final StreamSubscription<int> _reports;

  @override
  void initState() {
    super.initState();
    _blocks = BlockedUsers.instance.changes.listen((_) => _hideLocal());
    _reports = ReportedMessages.instance.reports.listen((_) => _hideLocal());
    load();
  }

  void _hideLocal() {
    if (mounted && sessionCurrent) {
      setState(() => items.removeWhere((item) => !visible(item)));
    }
  }

  @override
  void dispose() {
    _blocks.cancel();
    _reports.cancel();
    super.dispose();
  }

  Future<void> load({bool older = false}) async {
    if (!sessionCurrent || opening || (older && (busy || next == null))) return;
    final sequence = ++request;
    setState(() {
      busy = true;
      failed = false;
      failedOlder = false;
    });
    try {
      await Future.wait(
          [BlockedUsers.instance.load(), ReportedMessages.instance.load()]);
      if (!sessionCurrent || request != sequence) return;
      final page = await CommunityActivity.page(older ? next : null,
          unreadOnly: unreadOnly);
      if (!sessionCurrent || request != sequence) return;
      setState(() {
        if (!older) {
          read.clear();
          unreadCount = page.unread;
          through = page.through;
        }
        items = [
          if (older) ...items,
          ...page.items.where((e) => (!unreadOnly || !e.seen) && visible(e))
        ];
        next = page.next;
      });
      final id = pendingActivityId;
      if (id == null) return;
      var target = page.items.where((item) => item.id == id).firstOrNull;
      if (target == null && page.next != null && id < page.next!) {
        final olderPage = await CommunityActivity.page(id + 1);
        target = olderPage.items.where((item) => item.id == id).firstOrNull;
      }
      if (!mounted ||
          !sessionCurrent ||
          request != sequence ||
          pendingActivityId != id) {
        return;
      }
      pendingActivityId = null;
      if (!activityRouteActive(context)) return;
      if (target != null && visible(target)) {
        unawaited(open(target));
      } else {
        unavailable();
      }
    } catch (_) {
      if (sessionCurrent && request == sequence) {
        setState(() {
          failed = !older;
          failedOlder = older;
        });
      }
    } finally {
      if (mounted && request == sequence) setState(() => busy = false);
    }
  }

  void unavailable() {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(context.tr(
      pl: 'To powiadomienie jest już niedostępne.',
      en: 'This notification is no longer available.',
    ))));
  }

  Future<void> open(ActivityItem item, {bool saveReadOnly = false}) async {
    if (!sessionCurrent || opening || marking || !visible(item)) return;
    pendingActivityId = null;
    final sequence = request, attempt = ++openAttempt;
    setState(() => opening = true);
    var opened = saveReadOnly;
    try {
      // A failed post lookup must not remove the only way back to its thread
      // from the unread list. A failed read receipt can be retried on its own.
      if (!opened) {
        if (item.postId != null) {
          await widget.openPost(item.postId!);
        } else if (item.kind == 'invite' || item.kind == 'accepted') {
          await Navigator.push(
              context,
              MaterialPageRoute(
                  builder: (_) => TradeContactsScreen(authorId: item.author)));
        } else {
          unavailable();
          return;
        }
        opened = true;
      }
      if (!sessionCurrent || !visible(item) || item.seen || read.contains(item.id)) return;
      await CommunityActivity.read([item.id]);
      if (!sessionCurrent || sequence != request) return;
      setState(() {
        read.add(item.id);
        if ((unreadCount ?? 0) > 0) unreadCount = unreadCount! - 1;
        if (unreadOnly) items.removeWhere((e) => e.id == item.id);
      });
    } catch (_) {
      if (!mounted ||
          !sessionCurrent ||
          sequence != request ||
          !activityRouteActive(context)) {
        return;
      }
      final tr = context.tr;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(opened
            ? tr(pl: 'Nie zapisano statusu odczytu.',
                en: 'Could not save read status.')
            : tr(pl: 'Nie udało się otworzyć powiadomienia.',
                en: 'Could not open this notification.')),
        action: SnackBarAction(
          label: tr(pl: 'Ponów', en: 'Retry'),
          onPressed: () {
            if (!mounted ||
                !sessionCurrent ||
                sequence != request ||
                attempt != openAttempt ||
                !activityRouteActive(context)) {
              return;
            }
            open(item, saveReadOnly: opened);
          },
        ),
      ));
    } finally {
      if (mounted) {
        setState(() {
          opening = false;
          items.removeWhere((e) => !visible(e));
        });
      }
    }
  }

  void filter(bool value) {
    if (unreadOnly == value || opening || marking) return;
    pendingActivityId = null;
    setState(() {
      unreadOnly = value;
      items = [];
      next = null;
    });
    load();
  }

  Future<void> markAll() async {
    final cutoff = through;
    if (!sessionCurrent || cutoff == null || marking || opening) return;
    setState(() => marking = true);
    try {
      await CommunityActivity.readThrough(cutoff);
      if (!sessionCurrent) return;
      // Preserve the confirmed cutoff if the following GET fails. A newer
      // notification is not covered by the acknowledgement.
      setState(() {
        read.addAll(items.where((e) => e.id <= cutoff).map((e) => e.id));
        if (unreadOnly) items.removeWhere((e) => e.id <= cutoff);
        unreadCount = null;
        through = null;
      });
      await load();
    } catch (_) {
      if (mounted && sessionCurrent) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(context.tr(
                pl: 'Nie udało się oznaczyć powiadomień. Spróbuj ponownie.',
                en: 'Could not mark notifications as read. Try again.'))));
      }
    } finally {
      if (sessionCurrent) setState(() => marking = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!sessionCurrent) return sessionChanged();
    final tr = context.tr, theme = Theme.of(context);
    final showCount = unreadCount != null &&
        !ReportedMessages.instance.hasReports &&
        BlockedUsers.instance.count == 0;
    final unreadLabel = tr(pl: 'Nieprzeczytane', en: 'Unread');
    final locked = marking || opening;
    return Scaffold(
        appBar: workshopAppBar(context,
            feedbackId: 'activity',
            title: Text(tr(pl: 'Powiadomienia', en: 'Notifications')),
            actions: [
              IconButton(
                  tooltip: tr(
                      pl: 'Ustawienia powiadomień',
                      en: 'Notification settings'),
                  icon: const Icon(Icons.tune),
                  onPressed: locked ? null : () => Navigator.push(
                      context,
                      MaterialPageRoute(
                          builder: (_) =>
                              const CommunityNotificationSettings())))
            ]),
        body: WorkspaceBody(
            maxWidth: 720,
            child: RefreshIndicator(
                onRefresh: () async {
                  if (!locked) await load();
                },
                child: ListView(
                    physics: const AlwaysScrollableScrollPhysics(),
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
                    children: [
                      Wrap(spacing: 8, runSpacing: 4, children: [
                        ChoiceChip(
                            label: Text(tr(pl: 'Wszystkie', en: 'All')),
                            selected: !unreadOnly,
                            onSelected: locked ? null : (_) => filter(false)),
                        ChoiceChip(
                            label: Text(showCount
                                ? '$unreadLabel ($unreadCount)'
                                : unreadLabel),
                            selected: unreadOnly,
                            onSelected: locked ? null : (_) => filter(true)),
                      ]),
                      if ((unreadCount ?? 0) > 0 &&
                          through != null &&
                          items.isNotEmpty)
                        Align(
                            alignment: Alignment.centerRight,
                            child: TextButton(
                                onPressed: busy || locked ? null : markAll,
                                child: Text(tr(
                                    pl: 'Odczytaj wszystkie',
                                    en: 'Mark all as read')))),
                      const SizedBox(height: 8),
                      if (busy || locked) const LinearProgressIndicator(),
                      if (failed)
                        ListTile(
                            title: Text(tr(
                                pl: 'Nie udało się pobrać powiadomień.',
                                en: 'Could not load notifications.')),
                            trailing: IconButton(
                                onPressed: locked ? null : load,
                                tooltip: tr(pl: 'Ponów', en: 'Retry'),
                                icon: const Icon(Icons.refresh))),
                      if (!busy && !failed && items.isEmpty && next == null)
                        Padding(
                            padding: const EdgeInsets.symmetric(vertical: 32),
                            child: Column(children: [
                              Icon(Icons.notifications_none,
                                  size: 42, color: theme.colorScheme.primary),
                              const SizedBox(height: 12),
                              Text(
                                  tr(
                                      pl: unreadOnly
                                          ? 'Wszystkie powiadomienia odczytane'
                                          : 'Brak powiadomień',
                                      en: unreadOnly
                                          ? 'All notifications read'
                                          : 'No notifications yet'),
                                  textAlign: TextAlign.center,
                                  style: theme.textTheme.titleMedium)
                            ])),
                      if (items.isNotEmpty)
                        Card(
                            clipBehavior: Clip.antiAlias,
                            child: Column(children: [
                              for (final (index, item) in items.indexed) ...[
                                if (index > 0) const Divider(height: 1),
                                _ActivityRow(
                                    item: item,
                                    seen: item.seen || read.contains(item.id),
                                    onTap: busy || locked ? null : () => open(item)),
                              ],
                            ])),
                      if (next != null) ...[
                        if (failedOlder)
                          Text(
                              tr(
                                  pl: 'Nie udało się pobrać starszych powiadomień.',
                                  en: 'Could not load older notifications.'),
                              textAlign: TextAlign.center),
                        OutlinedButton(
                            onPressed: busy || locked
                                ? null
                                : () => load(older: true),
                            child: Text(failedOlder
                                ? tr(
                                    pl: 'Ponów pobieranie', en: 'Retry loading')
                                : tr(
                                    pl: 'Starsze powiadomienia',
                                    en: 'Older notifications'))),
                      ]
                    ]))));
  }
}

class _ActivityRow extends StatelessWidget {
  const _ActivityRow(
      {required this.item, required this.seen, required this.onTap});
  final ActivityItem item;
  final bool seen;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final compact = MediaQuery.sizeOf(context).width <
        MediaQuery.textScalerOf(context).scale(14) * 17;
    final initials = item.name
        .trim()
        .split(RegExp(r'\s+'))
        .where((word) => word.isNotEmpty)
        .take(2)
        .map((word) => word.characters.first.toUpperCase())
        .join();
    return ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
      onTap: onTap,
      leading: compact ? null : ExcludeSemantics(
          child: CircleAvatar(
              backgroundColor: colors.primaryContainer,
              foregroundColor: colors.onPrimaryContainer,
              child: initials.isEmpty || item.kind == 'published'
                  ? Icon(_kinds[item.kind]?.$1 ?? Icons.notifications_none)
                  : Text(initials))),
      title: Text(_action(context, item),
          style:
              TextStyle(fontWeight: seen ? FontWeight.w400 : FontWeight.w700)),
      subtitle: Text(communityTimestamp(context, item.at),
          style: Theme.of(context).textTheme.bodySmall),
      trailing: seen
          ? null
          : Semantics(
              label: context.tr(pl: 'Nieprzeczytane', en: 'Unread'),
              child: Icon(Icons.circle, size: 10, color: colors.primary)),
    );
  }
}

class CommunityNotificationSettings extends StatefulWidget {
  const CommunityNotificationSettings({super.key});
  @override
  State<CommunityNotificationSettings> createState() => _SettingsState();
}

class _SettingsState extends _SessionPage<CommunityNotificationSettings> {
  Map<String, bool>? settings;
  final pending = <String>{};
  bool failed = false;
  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load() async {
    setState(() => failed = false);
    try {
      final data = await CommunityActivity.preferences();
      if (sessionCurrent) setState(() => settings = data);
    } catch (_) {
      if (sessionCurrent) setState(() => failed = true);
    }
  }

  bool updatingPush = false;
  Future<void> retryRegistration() async {
    if (!sessionCurrent || updatingPush || !CommunityPush.instance.needsSync) return;
    setState(() => updatingPush = true);
    try {
      await CommunityPush.instance.restore();
    } catch (_) {
      // The persistent retry control stays visible if registration failed.
    } finally {
      if (sessionCurrent) setState(() => updatingPush = false);
    }
  }

  Future<void> changePush(bool enable) async {
    if (!sessionCurrent) return;
    setState(() => updatingPush = true);
    try {
      if (enable) {
        final allowed = await CommunityPush.instance.enable();
        if (!allowed && mounted && sessionCurrent) {
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(
              content: Text(context.tr(
                  pl: 'Zezwól na powiadomienia w ustawieniach telefonu.',
                  en: 'Allow notifications in your phone settings.'))));
        }
      } else {
        await CommunityPush.instance.disable();
      }
    } catch (_) {
      if (mounted && sessionCurrent && !CommunityPush.instance.pendingRemoval) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(context.tr(
                pl: 'Nie potwierdzono zmiany na tym urządzeniu. Spróbuj ponownie.',
                en: 'Device registration not confirmed. Try again.'))));
      }
    } finally {
      if (sessionCurrent) setState(() => updatingPush = false);
    }
  }

  Future<void> change(String kind, bool value) async {
    if (!sessionCurrent || !pending.add(kind)) return;
    setState(() {});
    try {
      await CommunityActivity.setPreference(kind, value);
      if (sessionCurrent) setState(() => settings![kind] = value);
    } catch (_) {
      if (mounted && sessionCurrent) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(context.tr(
                pl: 'Nie zapisano ustawienia. Spróbuj ponownie.',
                en: 'Could not save setting. Try again.'))));
      }
    } finally {
      if (sessionCurrent) setState(() => pending.remove(kind));
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!sessionCurrent) return sessionChanged();
    final tr = context.tr;
    final compact = MediaQuery.sizeOf(context).width <
        22 * MediaQuery.textScalerOf(context).scale(14) + 52;
    final inset = compact ? EdgeInsets.zero : null;
    return Scaffold(
        appBar: workshopAppBar(context,
            feedbackId: 'activity',
            title: Text(
                tr(pl: 'Ustawienia powiadomień', en: 'Notification settings'))),
        body: WorkspaceBody(
            maxWidth: 720,
            child: ListView(padding: const EdgeInsets.all(16), children: [
              if (CommunityPush.supported) ...[
                ListenableBuilder(
                    listenable: CommunityPush.instance,
                    builder: (context, _) {
                      final push = CommunityPush.instance;
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          SwitchListTile(
                              contentPadding: inset,
                              secondary: compact ? null : const Icon(Icons.phone_android),
                              title: Text(tr(
                                  pl: 'Powiadomienia na tym telefonie',
                                  en: 'Notifications on this phone')),
                              value: push.enabled,
                              onChanged: updatingPush || push.pendingRemoval ? null : changePush),
                          if (updatingPush) const LinearProgressIndicator(),
                          if (push.needsSync && !updatingPush) ...[
                            Semantics(
                              liveRegion: true,
                              child: Text(tr(
                                pl: 'Brak potwierdzenia z serwera. Powiadomienia mogą nie docierać na ten telefon.',
                                en: 'The server has not confirmed this device. You may miss notifications.',
                              )),
                            ),
                            const SizedBox(height: 8),
                            OutlinedButton.icon(
                              key: const Key('push-register-retry'),
                              onPressed: retryRegistration,
                              icon: const Icon(Icons.refresh),
                              label: Text(tr(pl: 'Ponów połączenie', en: 'Retry connection')),
                            ),
                          ],
                          if (push.pendingRemoval && !updatingPush) ...[
                            Padding(
                              padding: const EdgeInsets.only(bottom: 8),
                              child: Text(
                                tr(pl: 'W aplikacji wyłączone. Połącz się z internetem i ponów próbę, aby wyłączyć je też na telefonie.',
                                   en: 'Off in the app. Connect and retry to finish turning off phone notifications.'),
                                style: TextStyle(color: Theme.of(context).colorScheme.onSurface),
                              ),
                            ),
                            OutlinedButton.icon(
                              onPressed: () => changePush(false),
                              icon: const Icon(Icons.refresh),
                              label: Text(tr(pl: 'Ponów wyłączanie', en: 'Retry turning off')),
                            ),
                          ],
                        ],
                      );
                    }),
                const Divider(),
              ],
              if (settings == null && !failed) const LinearProgressIndicator(),
              if (failed)
                OutlinedButton(
                    onPressed: load,
                    child: Text(tr(
                        pl: 'Ponów pobieranie ustawień',
                        en: 'Retry loading settings'))),
              if (settings != null)
                for (final entry in _kinds.entries)
                  SwitchListTile(
                      contentPadding: inset,
                      secondary: compact ? null : Icon(entry.value.$1),
                      title: Text(tr(pl: entry.value.$2, en: entry.value.$3)),
                      value: settings![entry.key] ?? true,
                      onChanged: pending.contains(entry.key)
                          ? null
                          : (v) => change(entry.key, v))
            ])));
  }
}
