part of 'chat_screen.dart';

class CommunityBoardScreen extends StatefulWidget {
  const CommunityBoardScreen({super.key});
  @override
  State<CommunityBoardScreen> createState() => _CommunityBoardState();
}

class _CommunityBoardState extends State<CommunityBoardScreen> {
  final _chat = ChatService.instance;
  final _account = AccountService.instance;
  List<ChatMessage> _posts = [];
  int? _cursor;
  int _request = 0;
  bool _loading = true, _failed = false;
  final _changing = <int>{};
  late int _revision;
  @override
  void initState() {
    super.initState();
    _revision = _account.sessionRevision;
    _account.addListener(_identityChanged);
    _load();
  }

  void _identityChanged() {
    if (_revision == _account.sessionRevision) return;
    _revision = _account.sessionRevision;
    _posts = [];
    _cursor = null;
    _load();
  }

  @override
  void dispose() {
    _account.removeListener(_identityChanged);
    super.dispose();
  }

  Future<void> _load({bool older = false}) async {
    if (older && (_loading || _cursor == null)) return;
    final req = ++_request;
    setState(() {
      _loading = true;
      _failed = false;
    });
    try {
      await Future.wait(
          [BlockedUsers.instance.load(), ReportedMessages.instance.load()]);
      final batch = await _chat.listMessageBatch('board',
          limit: 25, beforeId: older ? _cursor : null);
      if (!mounted || req != _request) return;
      final rows = batch.messages.reversed.toList();
      setState(() {
        _posts = [if (older) ..._posts, ...rows];
        _cursor = rows.length == 25 ? rows.last.id : null;
      });
    } catch (_) {
      if (mounted && req == _request) setState(() => _failed = true);
    } finally {
      if (mounted && req == _request) setState(() => _loading = false);
    }
  }

  bool _visible(ChatMessage m) =>
      !BlockedUsers.instance.isBlockedAny([m.authorId, m.deviceId]) &&
      !ReportedMessages.instance.isReported(m.id);
  void _error(String pl, String en) {
    if (mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(context.tr(pl: pl, en: en))));
    }
  }

  Future<void> _like(ChatMessage m) async {
    if (!_changing.add(m.id)) return;
    setState(() {});
    try {
      if (_account.account == null) {
        _error('Aby polubić wpis, zaloguj się na konto.',
            'Sign in to like a post.');
        await Navigator.push(
            context, MaterialPageRoute(builder: (_) => const AccountScreen()));
      } else {
        final activity = await _chat.setPostLike(m.id, !m.liked);
        if (mounted) {
          setState(() => _posts = [
                for (final p in _posts)
                  p.id == m.id ? p.withActivity(activity) : p
              ]);
        }
      }
    } catch (_) {
      _error('Nie udało się zapisać reakcji.', 'Could not save your reaction.');
    } finally {
      if (mounted) setState(() => _changing.remove(m.id));
    }
  }

  Future<void> _thread(ChatMessage m) async {
    await Navigator.push(
        context,
        MaterialPageRoute(
            builder: (_) => _RoomView(
                post: m,
                room: ChatRoom(
                    id: 'thread-${m.id}',
                    namePl: 'Komentarze',
                    nameEn: 'Comments',
                    descPl: '',
                    descEn: ''))));
    if (mounted) await _load();
  }

  Future<void> _action(ChatMessage m, String action) async {
    final tr = context.tr;
    final label = switch (action) {
      'delete' => tr(
          pl: 'Usunąć wpis wraz z komentarzami?',
          en: 'Delete this post and its comments?'),
      'block' => tr(pl: 'Zablokować tego autora?', en: 'Block this author?'),
      _ => tr(
          pl: 'Zgłosić wpis do moderacji?',
          en: 'Report this post to moderation?')
    };
    final ok = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(title: Text(label), actions: [
              TextButton(
                  onPressed: () => Navigator.pop(c, false),
                  child: Text(MaterialLocalizations.of(c).cancelButtonLabel)),
              FilledButton(
                  onPressed: () => Navigator.pop(c, true),
                  child: Text(tr(pl: 'Potwierdź', en: 'Confirm')))
            ]));
    if (ok != true || !mounted) return;
    try {
      if (action == 'delete') {
        await _chat.deletePost(m.id);
      } else if (action == 'report') {
        await _chat.report(m.id);
        await ReportedMessages.instance.add(m.id);
      } else {
        await BlockedUsers.instance.block(m.blockKey, m.nickname);
      }
      if (mounted) {
        setState(() => _posts.removeWhere((p) => p.id == m.id || !_visible(p)));
      }
    } catch (_) {
      _error('Zmiana nie została potwierdzona. Spróbuj ponownie.',
          'Change not confirmed. Please retry.');
    }
  }

  Future<void> _newPost() async {
    if (_account.account == null) {
      await Navigator.push(
          context, MaterialPageRoute(builder: (_) => const AccountScreen()));
      if (!mounted || _account.account == null) return;
    }
    final posted = await Navigator.push<bool>(
        context, MaterialPageRoute(builder: (_) => const _NewBoardPost()));
    if (posted == true && mounted) await _load();
  }

  @override
  Widget build(BuildContext context) {
    final tr = context.tr;
    final rows = _posts.where(_visible).toList();
    final colors = Theme.of(context).colorScheme;
    return Scaffold(
        appBar: workshopAppBar(context,
            title: Text(tr(pl: 'Społeczność', en: 'Community')),
            actions: [
              IconButton(
                  tooltip: tr(pl: 'Pokoje czatu', en: 'Chat rooms'),
                  icon: const Icon(Icons.forum_outlined),
                  onPressed: () async {
                    await Navigator.push(context,
                        MaterialPageRoute(builder: (_) => const ChatScreen()));
                    if (mounted) await _load();
                  })
            ]),
        body: WorkspaceBody(
            maxWidth: 720,
            child: RefreshIndicator(
                onRefresh: _load,
                child: ListView(
                    physics: const AlwaysScrollableScrollPhysics(),
                    padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
                    children: [
                      Text(tr(pl: 'Tablica fachowców', en: 'Trade board'),
                          style: Theme.of(context).textTheme.headlineSmall),
                      const SizedBox(height: 12),
                      FilledButton.icon(
                          onPressed: _newPost,
                          icon: const Icon(Icons.edit_outlined),
                          label: Text(tr(pl: 'Dodaj wpis', en: 'Create post'))),
                      const SizedBox(height: 12),
                      if (_loading) const LinearProgressIndicator(),
                      if (_failed)
                        ListTile(
                            title: Text(tr(
                                pl: 'Nie udało się pobrać wpisów.',
                                en: 'Could not load posts.')),
                            trailing: IconButton(
                                onPressed: () => _load(),
                                tooltip: tr(pl: 'Ponów', en: 'Retry'),
                                icon: const Icon(Icons.refresh))),
                      if (!_failed && !_loading && rows.isEmpty)
                        Padding(
                            padding: const EdgeInsets.symmetric(vertical: 32),
                            child: Column(children: [
                              Icon(Icons.forum_outlined,
                                  size: 38, color: colors.primary),
                              const SizedBox(height: 12),
                              Text(
                                  tr(
                                      pl: 'Brak widocznych wpisów',
                                      en: 'No visible posts'),
                                  style:
                                      Theme.of(context).textTheme.titleMedium),
                              const SizedBox(height: 6),
                              Text(
                                  tr(
                                      pl: 'Zadaj pytanie z warsztatu lub podziel się rozwiązaniem.',
                                      en: 'Ask a workshop question or share a solution.'),
                                  textAlign: TextAlign.center)
                            ])),
                      for (final m in rows)
                        Card(
                            margin: const EdgeInsets.only(bottom: 12),
                            child: Padding(
                                padding:
                                    const EdgeInsets.fromLTRB(16, 12, 8, 6),
                                child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Row(children: [
                                        CircleAvatar(
                                            backgroundColor: colors.primaryContainer,
                                            child: Icon(Icons.person_outline, color: colors.onPrimaryContainer)),
                                        const SizedBox(width: 12),
                                        Expanded(
                                            child: Column(
                                                crossAxisAlignment:
                                                    CrossAxisAlignment.start,
                                                children: [
                                              Text(m.nickname,
                                                  style: Theme.of(context)
                                                      .textTheme
                                                      .titleMedium),
                                              Text(
                                                  '${MaterialLocalizations.of(context).formatShortDate(m.createdAt.toLocal())} · ${TimeOfDay.fromDateTime(m.createdAt.toLocal()).format(context)}',
                                                  style: Theme.of(context)
                                                      .textTheme
                                                      .bodySmall)
                                            ])),
                                        PopupMenuButton<String>(
                                            onSelected: (v) => _action(m, v),
                                            itemBuilder: (_) => [
                                                  if (m.mine == true)
                                                    PopupMenuItem(
                                                        value: 'delete',
                                                        child: Text(tr(
                                                            pl: 'Usuń wpis',
                                                            en: 'Delete post')))
                                                  else ...[
                                                    PopupMenuItem(
                                                        value: 'report',
                                                        child: Text(tr(
                                                            pl: 'Zgłoś wpis',
                                                            en: 'Report post'))),
                                                    PopupMenuItem(
                                                        value: 'block',
                                                        child: Text(tr(
                                                            pl: 'Zablokuj autora',
                                                            en: 'Block author')))
                                                  ]
                                                ])
                                      ]),
                                      Padding(
                                          padding: const EdgeInsets.symmetric(
                                              vertical: 12),
                                          child: SelectableText(m.text)),
                                      const Divider(height: 1),
                                      Wrap(spacing: 4, children: [
                                        TextButton.icon(
                                            onPressed: _changing.contains(m.id)
                                                ? null
                                                : () => _like(m),
                                            icon: Icon(
                                                m.liked
                                                    ? Icons.thumb_up
                                                    : Icons.thumb_up_outlined,
                                                size: 18),
                                            label: Text(
                                                '${m.liked ? tr(pl: "Lubisz", en: "Liked") : tr(pl: "Lubię", en: "Like")} · ${m.likes}')),
                                        TextButton.icon(
                                            onPressed: () => _thread(m),
                                            icon: const Icon(
                                                Icons.chat_bubble_outline,
                                                size: 18),
                                            label: Text(
                                                '${tr(pl: "Komentarze", en: "Comments")} · ${m.comments}'))
                                      ])
                                    ]))),
                      if (_cursor != null)
                        OutlinedButton(
                            onPressed:
                                _loading ? null : () => _load(older: true),
                            child: Text(
                                tr(pl: 'Starsze wpisy', en: 'Older posts')))
                    ]))));
  }
}

class _NewBoardPost extends StatefulWidget {
  const _NewBoardPost();
  @override
  State<_NewBoardPost> createState() => _NewBoardPostState();
}

class _NewBoardPostState extends State<_NewBoardPost> {
  final text = TextEditingController();
  String? key, sentText, error;
  bool busy = false;
  late final int revision;
  @override
  void initState() {
    super.initState();
    revision = AccountService.instance.sessionRevision;
  }

  @override
  void dispose() {
    text.dispose();
    super.dispose();
  }

  Future<void> send() async {
    if (busy) return;
    final value = text.text.trim();
    if (value.isEmpty || value.length > 400) {
      setState(() => error = context.tr(
          pl: 'Wpis musi mieć od 1 do 400 znaków.',
          en: 'Write a post between 1 and 400 characters.'));
      return;
    }
    setState(() {
      busy = true;
      error = null;
    });
    try {
      if (revision != AccountService.instance.sessionRevision) {
        throw StateError('session');
      }
      if (!await ensureCommunityAccess(context) || !mounted) return;
      if (revision != AccountService.instance.sessionRevision) {
        throw StateError('session');
      }
      if (sentText != value) {
        key = ChatService.newIdempotencyKey();
        sentText = value;
      }
      await ChatService.instance
          .postMessage(room: 'board', text: value, idempotencyKey: key);
      if (mounted) Navigator.pop(context, true);
    } catch (_) {
      if (mounted) {
        setState(() => error = context.tr(
            pl: 'Nie potwierdzono publikacji. Treść pozostała w formularzu.',
            en: 'Publication not confirmed. Your text is still here.'));
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final tr = context.tr;
    return Scaffold(
        appBar: workshopAppBar(context,
            title: Text(tr(pl: 'Nowy wpis', en: 'New post'))),
        body: WorkspaceBody(
            maxWidth: 660,
            child: ListView(padding: const EdgeInsets.all(20), children: [
              Text(tr(
                  pl: 'Wpis publiczny pod Twoim imieniem i nazwiskiem.',
                  en: 'This public post will show your profile name.')),
              const SizedBox(height: 16),
              TextField(
                  controller: text,
                  enabled: !busy,
                  maxLength: 400,
                  minLines: 4,
                  maxLines: 9,
                  decoration: InputDecoration(
                      labelText: tr(pl: 'Treść wpisu', en: 'Post text'),
                      alignLabelWithHint: true,
                      hintText: tr(
                          pl: 'O co chcesz zapytać innych fachowców?',
                          en: 'What would you like to ask other tradespeople?'))),
              if (error != null)
                Text(error!,
                    style:
                        TextStyle(color: Theme.of(context).colorScheme.error)),
              FilledButton.icon(
                  onPressed: busy ? null : send,
                  icon: const Icon(Icons.send_outlined),
                  label: Text(tr(pl: 'Opublikuj', en: 'Publish')))
            ])));
  }
}
