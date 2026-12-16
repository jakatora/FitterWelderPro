part of 'chat_screen.dart';

enum BoardSection { feed, people, saved }

class CommunityBoardScreen extends StatefulWidget {
  const CommunityBoardScreen({super.key, this.section = BoardSection.feed, this.sectionTabs});
  final Widget? sectionTabs;
  final BoardSection section;
  @override
  State<CommunityBoardScreen> createState() => _CommunityBoardState();
}

class _CommunityBoardState extends State<CommunityBoardScreen> with WidgetsBindingObserver {
  final _chat = ChatService.instance;
  final _account = AccountService.instance;
  List<ChatMessage> _posts = [];
  int? _cursor;
  CommunityScore? _score;
  List<int> _saved = [];
  final _search = TextEditingController();
  String get _query => _search.text.trim();
  bool _failedOlder = false;

  bool _matches(String text) {
    if (_query.isEmpty) return true;
    final folded = foldSearchText(text);
    final compact = folded.replaceAll(' ', '');
    final original = text.toLowerCase();
    return _query.toLowerCase().split(RegExp(r'\s+')).every((word) {
      if (original.contains(word)) return true;
      final term = foldSearchText(word);
      if (term.isEmpty ||
          RegExp(r'[^a-z0-9ąćęłńóśźż./,×°Øø-]').hasMatch(word)) {
        return false;
      }
      return folded.contains(term) ||
          (RegExp(r'[0-9]').hasMatch(term) &&
              compact.contains(term.replaceAll(' ', '')));
    });
  }

  Widget _searchBox(bool people) {
    final tr = context.tr;
    return FieldCaption(
        label: people
            ? tr(pl: 'Osoba, zawód lub metoda', en: 'Name, trade or process')
            : tr(pl: 'Treść lub autor', en: 'Text or author'),
        builder: (label, _) => TextField(
              key: ValueKey(_revision),
              controller: _search,
              textInputAction: TextInputAction.search,
              onChanged: (_) => setState(() {}),
              decoration: InputDecoration(
                  prefixIcon: const Icon(Icons.search),
                  suffixIcon: _search.text.isEmpty
                      ? null
                      : IconButton(
                          tooltip: tr(
                              pl: 'Wyczyść wyszukiwanie', en: 'Clear search'),
                          onPressed: () => setState(_search.clear),
                          icon: const Icon(Icons.close)),
                  labelText: label),
            ));
  }

  bool _onlyContacts = false, _contactsFailed = false, _contactsLoading = false;
  List<TradeContact> _contacts = [];
  int _contactRequest = 0;

  bool _saving = false;
  int _request = 0;
  bool _loading = true, _failed = false;
  final _changing = <int>{};
  late int _revision;
  @override
  void initState() {
    super.initState();
    _revision = _account.sessionRevision;
    _account.addListener(_identityChanged);
    BoardBookmarks.changed.addListener(_bookmarkChanged);
    WidgetsBinding.instance.addObserver(this);
    _load();
  }

  bool _recoveringWeld = false;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) unawaited(_resumeWeld());
  }

  Future<void> _resumeWeld() async {
    if (!mounted || _recoveringWeld || kIsWeb ||
        defaultTargetPlatform != TargetPlatform.android) {
      return;
    }
    final session = LocalRecordSession.capture();
    bool active() => mounted && session.isCurrent &&
        _account.account != null && hasCommunityAccess &&
        widget.section == BoardSection.feed &&
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed &&
        TickerMode.valuesOf(context).enabled && ModalRoute.isCurrentOf(context) == true;
    if (!active()) return;
    _recoveringWeld = true;
    try {
      final owner = await session.captureOwner();
      if (!active()) return;
      final bytes = await recoverWeldPhoto(owner);
      if (bytes == null || !active() || !mounted) return;
      final use = await showOwnerBoundDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          scrollable: true,
          title: Text(
            ctx.tr(pl: 'Odzyskano zdjęcie spoiny', en: 'Weld photo recovered'),
            style: Theme.of(ctx).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.bold),
          ),
          content: Column(mainAxisSize: MainAxisSize.min, children: [
            Text(ctx.tr(
                pl: 'Dodać do szkicu zagadki? Zdjęcie nadal jest prywatne.',
                en: 'Add to your challenge draft? The photo is still private.')),
            const SizedBox(height: 12),
            Image.memory(bytes,
                height: math.min(156.0, MediaQuery.sizeOf(ctx).height * .20),
                fit: BoxFit.contain),
          ]),
          actions: [
            TextButton(
              key: const Key('weld-restore-skip'),
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(ctx.tr(pl: 'Pomiń', en: 'Skip'))),
            FilledButton(
              key: const Key('weld-restore-use'),
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(ctx.tr(pl: 'Użyj', en: 'Use'))),
          ],
        ),
      );
      if (use != true || !active() || !mounted) return;
      final added = await Navigator.push(context, ownerBoundPageRoute<bool>(
          builder: (_) => WeldComposer(recoveredPhoto: bytes)));
      if (!mounted || !session.isCurrent) return;
      if (added == true) _confirmWeldPublication(context);
      await _load();
    } catch (_) {
      if (mounted && active()) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(
            context.tr(pl: 'Nie udało się odzyskać zdjęcia. Wybierz je ponownie.',
                en: 'Could not recover the photo. Choose it again.'))));
      }
    } finally {
      _recoveringWeld = false;
    }
  }

  void _identityChanged() {
    if (_revision == _account.sessionRevision) return;
    _revision = _account.sessionRevision;
    _posts = [];
    _contacts = [];
    _onlyContacts = false;
    _contactsFailed = false;
    _contactsLoading = false;
    _search.clear();
    _changing.clear();
    _saving = false;
    _contactRequest++;
    _saved = [];
    _cursor = null;
    _score = null;
    _load();
  }

  @override
  void dispose() {
    _search.dispose();
    _account.removeListener(_identityChanged);
    WidgetsBinding.instance.removeObserver(this);
    BoardBookmarks.changed.removeListener(_bookmarkChanged);
    super.dispose();
  }

  Future<ChatMessage?> _readPost(int id) async {
    final batch = await _chat.listMessageBatch('board',
        beforeId: id + 1, limit: 1);
    // A deleted or moderated post can be replaced by its neighbour in the API.
    return batch.messages.where((m) => m.id == id).firstOrNull;
  }

  Future<void> _load({bool older = false}) async {
    if (older && (_loading || _cursor == null)) return;
    if (!older && widget.section == BoardSection.people) {
      unawaited(_loadContacts());
    }
    final req = ++_request;
    setState(() {
      _loading = true;
      _failed = false;
      _failedOlder = false;
    });
    try {
      await Future.wait(
          [BlockedUsers.instance.load(), ReportedMessages.instance.load()]);
      final owner = await LocalRecordOwner.capture();
      final saved = await BoardBookmarks.read(owner);
      final isSaved = widget.section == BoardSection.saved;
      final rows = <ChatMessage>[];
      CommunityScore? score;
      int? next;
      if (isSaved) {
        final offset = older ? _cursor ?? 0 : 0;
        final page = saved.skip(offset).take(12).toList();
        // Request the exact current post. Removed or moderated posts stay hidden.
        for (var start = 0; start < page.length; start += 4) {
          owner.requireCurrent();
          if (!mounted || req != _request) return;
          final group = page.skip(start).take(4);
          final found = await Future.wait(group.map(_readPost));
          rows.addAll(found.whereType<ChatMessage>());
        }
        if (offset + page.length < saved.length) next = offset + page.length;
      } else {
        final batch = await _chat.listMessageBatch('board',
            limit: 25, beforeId: older ? _cursor : null);
        rows.addAll(batch.messages.reversed);
        score = batch.score;
        next = rows.length == 25 ? rows.last.id : null;
      }
      owner.requireCurrent();
      if (!mounted || req != _request) return;
      setState(() {
        _posts = [if (older) ..._posts, ...rows];
        _saved = saved;
        _cursor = next;
        if (!older) _score = score;
      });
    } catch (_) {
      if (mounted && req == _request) {
        setState(() {
          _failed = !older;
          _failedOlder = older;
        });
      }
    } finally {
      if (mounted && req == _request) setState(() => _loading = false);
    }
  }

  bool? _wasActive;
  bool _threadOpen = false;
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final active = TickerMode.valuesOf(context).enabled;
    if (active && ModalRoute.isCurrentOf(context) == true) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _resumeWeld());
    }
    if (active && _wasActive == false && !_threadOpen) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _load();
      });
    }
    _wasActive = active;
  }

  Future<void> _bookmarkChanged() async {
    final rev = _revision;
    try {
      final owner = await LocalRecordOwner.capture();
      final saved = await BoardBookmarks.read(owner);
      if (!mounted || rev != _revision) return;
      if (widget.section == BoardSection.saved) {
        final remaining = saved.toSet();
        final removed = _saved.where((id) => !remaining.contains(id)).toSet();
        // Removing a local bookmark must work even after the connection drops.
        // Adjust the offset by removed IDs in the already visited pages only.
        if (removed.isNotEmpty &&
            _saved.length - removed.length == saved.length) {
          final visited = _saved
              .take(_cursor ?? _saved.length)
              .where(remaining.contains)
              .length;
          setState(() {
            _request++;
            _loading = false;
            _posts.removeWhere((m) => removed.contains(m.id));
            _cursor = visited < saved.length ? visited : null;
            _saved = saved;
            if (saved.isEmpty) _failed = _failedOlder = false;
          });
          return;
        }
        await _load();
        return;
      }
      setState(() => _saved = saved);
    } catch (_) {/* A session transition refreshes the board. */}
  }

  Future<void> _bookmark(ChatMessage m) async {
    if (_saving) return;
    final save = !_saved.contains(m.id);
    final revision = _revision;
    setState(() => _saving = true);
    try {
      final owner = await LocalRecordOwner.capture();
      if (!mounted || revision != _revision) return;
      await BoardBookmarks.setSaved(owner, m.id, save);
    } catch (_) {
      if (mounted && revision == _revision) {
        _error('Nie udało się zmienić zakładki.',
            'Could not update the bookmark.');
      }
    } finally {
      if (mounted && revision == _revision) setState(() => _saving = false);
    }
  }

  String _profession(ChatMessage m) {
    final value = m.professionalProfile?['profession'];
    return value is String ? value.trim() : '';
  }

  Iterable<String> _methods(ChatMessage m) {
    final values = m.professionalProfile?['processes'];
    return values is List
        ? values
            .whereType<String>()
            .map((v) => v.trim())
            .where((v) => v.isNotEmpty)
            .toSet()
        : const <String>[];
  }

  Widget _avatar(ChatMessage m) => TradeAvatar(m.nickname);

  Future<bool> _contactAccount() async {
    if (_account.account == null) {
      await Navigator.push(
          context, MaterialPageRoute(builder: (_) => const AccountScreen()));
    }
    return mounted && _account.account != null;
  }

  Future<void> _loadContacts() async {
    final request = ++_contactRequest;
    if (_account.account == null) return;
    setState(() => _contactsLoading = true);
    try {
      await BlockedUsers.instance.load();
      final contacts = await TradeContacts.load();
      if (!mounted || request != _contactRequest) return;
      setState(() {
        _contacts = contacts
            .where((c) => !BlockedUsers.instance.isBlockedAny([c.authorId]))
            .toList();
        _contactsFailed = false;
      });
    } catch (_) {
      if (mounted && request == _contactRequest) {
        setState(() => _contactsFailed = true);
      }
    } finally {
      if (mounted && request == _contactRequest) {
        setState(() => _contactsLoading = false);
      }
    }
  }

  Future<void> _openContacts({String? contactId}) async {
    if (!await _contactAccount() || !mounted) return;
    await Navigator.push(
        context,
        MaterialPageRoute(
            builder: (_) => TradeContactsScreen(
                invitationsOnly: contactId == null, contactId: contactId)));
    if (mounted) await _loadContacts();
  }

  Future<void> _activity() async {
    if (!await _contactAccount() || !mounted) return;
    await Navigator.push(
        context,
        MaterialPageRoute(
            builder: (c) => CommunityActivityScreen(
                openPost: (id) => openActivityPost(c, id))));
    if (mounted) await _load();
  }

  Future<void> _author(ChatMessage m) async {
    final tr = context.tr;
    final list =
        _posts.where((p) => p.blockKey == m.blockKey && _visible(p)).toList();
    final profile = m.professionalProfile;
    final methods = _methods(m);
    final qualifications = profile?['qualifications'];
    final trade = profile?['trade'];
    final years = profile?['experienceYears'];
    final selected = await Navigator.push<ChatMessage>(context,
        MaterialPageRoute(builder: (c) {
      final theme = Theme.of(c);
      return Scaffold(
        appBar: workshopAppBar(c,
            feedbackId: 'community_board',
            title: Text(tr(pl: 'Profil fachowca', en: 'Trade profile'))),
        body: WorkspaceBody(
            maxWidth: 720,
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 28),
              children: [
                Card(
                    clipBehavior: Clip.antiAlias,
                    child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          const TradeProfileCover(),
                          Padding(
                              padding: const EdgeInsets.all(16),
                              child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Row(children: [
                                      _avatar(m),
                                      const SizedBox(width: 14),
                                      Expanded(
                                          child: Column(
                                              crossAxisAlignment:
                                                  CrossAxisAlignment.start,
                                              children: [
                                            Text(m.nickname,
                                                style:
                                                    theme.textTheme.titleLarge),
                                            if (_profession(m).isNotEmpty)
                                              Text(_profession(m)),
                                          ])),
                                    ]),
                                    if (m.mine != true) ...[
                                      const SizedBox(height: 12),
                                      Wrap(
                                          spacing: 8,
                                          runSpacing: 6,
                                          children: [
                                            FollowAuthorButton(
                                                authorId: m.blockKey,
                                                postId: m.id,
                                                ensureAccount: _contactAccount),
                                            AuthorContactButton(
                                                postId: m.id,
                                                authorId: m.blockKey,
                                                ensureAccount: _contactAccount),
                                          ]),
                                    ],
                                  ])),
                        ])),
                if (methods.isNotEmpty) ...[
                  const SizedBox(height: 16),
                  Text(tr(pl: 'Metody pracy', en: 'Processes'),
                      style: theme.textTheme.labelLarge),
                  Wrap(spacing: 8, runSpacing: 4, children: [
                    for (final method in methods) Chip(label: Text(method)),
                  ]),
                ],
                if (years is int && years > 0)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.work_outline),
                    title: Text(tr(
                        pl: 'Doświadczenie w latach',
                        en: 'Years of experience')),
                    subtitle: Text('$years'),
                  ),
                if (qualifications is String &&
                    qualifications.trim().isNotEmpty)
                  ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: const Icon(Icons.workspace_premium_outlined),
                      title: Text(tr(pl: 'Kwalifikacje', en: 'Qualifications')),
                      subtitle: Text(qualifications.trim())),
                for (final f in TradeField.values)
                  if (f.value(trade).isNotEmpty)
                    ListTile(
                      contentPadding:EdgeInsets.zero,
                      leading:Icon(switch(f){
                        TradeField.materials=>Icons.layers_outlined,
                        TradeField.languages=>Icons.translate,
                        TradeField.availability=>Icons.event_available_outlined,
                        TradeField.portfolio=>Icons.work_history_outlined,
                      }),
                      title:Text(tr(pl:f.pl,en:f.en)),subtitle:Text(f.value(trade))),
                const Divider(height: 24),
                Text(tr(pl: 'Wpisy na tablicy', en: 'Board posts'),
                    style: theme.textTheme.titleMedium),
                for (final p in list)
                  ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(
                          p.text.isEmpty && p.hasPhoto
                              ? tr(pl: 'Zdjęcie', en: 'Photo')
                              : p.text,
                          maxLines: 3,
                          overflow: TextOverflow.ellipsis),
                      trailing: const Icon(Icons.chat_bubble_outline),
                      onTap: () => Navigator.pop(c, p)),
              ],
            )),
      );
    }));
    if (mounted && widget.section == BoardSection.people) {
      unawaited(_loadContacts());
    }
    if (selected != null && mounted && _visible(selected)) {
      await _thread(selected);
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
    final revision = _revision;
    setState(() {});
    try {
      if (_account.account == null) {
        _error('Aby polubić wpis, zaloguj się na konto.',
            'Sign in to like a post.');
        await Navigator.push(
            context, MaterialPageRoute(builder: (_) => const AccountScreen()));
      } else {
        final activity = await _chat.setPostLike(m.id, !m.liked);
        if (mounted && revision == _revision) {
          setState(() => _posts = [
                for (final p in _posts)
                  p.id == m.id ? p.withActivity(activity) : p
              ]);
        }
      }
    } catch (_) {
      if (revision != _revision) return;
      _error('Nie udało się zapisać reakcji.', 'Could not save your reaction.');
    } finally {
      if (mounted && revision == _revision) {
        setState(() => _changing.remove(m.id));
      }
    }
  }

  Future<void> _thread(ChatMessage m) async {
    if (_threadOpen) return;
    final revision = _revision;
    _threadOpen = true;
    try {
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
    } finally {
      // The route can re-enable TickerMode after the pop future completes.
      // Refresh this post only, preserving older pages and the search result.
      _wasActive = null;
      _threadOpen = false;
    }
    if (!mounted || revision != _revision) return;
    await _refreshPost(m.id);
  }

  Future<void> _refreshPost(int id) async {
    final previous = _posts.where((p) => p.id == id).firstOrNull;
    if (previous == null) return;
    final revision = _revision;
    bool stillListed() =>
        revision == _revision && _posts.contains(previous);
    try {
      final updated = await _readPost(id);
      if (!mounted || !stillListed()) return;
      setState(() {
        final index = _posts.indexOf(previous);
        if (updated == null || !_visible(updated)) {
          _posts.removeAt(index);
        } else {
          _posts[index] = updated;
        }
      });
    } catch (_) {
      if (!mounted || !stillListed()) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(context.tr(
            pl: 'Nie udało się odświeżyć wpisu.',
            en: 'Could not refresh the post.')),
        action: SnackBarAction(
          label: context.tr(pl: 'Odśwież wpis', en: 'Refresh post'),
          onPressed: () {
            if (mounted && stillListed()) _refreshPost(id);
          },
        ),
      ));
    }
  }

  Future<void> _action(ChatMessage m, String action) async {
    final tr = context.tr;
    final revision = _revision;
    if (!_posts.contains(m) || !_visible(m)) return;
    if (action == 'translate') {
      await showMessageGlossary(context, m);
      return;
    }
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
        builder: (c) =>
            AlertDialog(scrollable: true, title: Text(label), actions: [
              TextButton(
                  onPressed: () => Navigator.pop(c, false),
                  child: Text(tr(pl: 'Anuluj', en: 'Cancel'))),
              FilledButton(
                  onPressed: () => Navigator.pop(c, true),
                  child: Text(tr(pl: 'Potwierdź', en: 'Confirm')))
            ]));
    if (ok != true || !mounted || revision != _revision) return;
    var persisted = true;
    try {
      if (action == 'delete') {
        await _chat.deletePost(m.id);
      } else if (action == 'report') {
        await _chat.report(m.id);
        if (!mounted || revision != _revision) return;
        persisted = await ReportedMessages.instance.add(m.id);
      } else {
        persisted = await BlockedUsers.instance.block(m.blockKey, m.nickname);
      }
      if (!mounted || revision != _revision) return;
      setState(() => _posts.removeWhere((p) => p.id == m.id || !_visible(p)));
      if (!persisted) {
        _error(
          action == 'report'
              ? 'Zgłoszono. Wpis ukryty tylko na czas tej sesji.'
              : 'Nie udało się zapisać blokady. Działa tylko w tej sesji.',
          action == 'report'
              ? 'Reported. This post is hidden only for this session.'
              : 'Could not save the block. It applies only to this session.',
        );
      }
    } catch (_) {
      if (revision != _revision) return;
      _error('Zmiana nie została potwierdzona. Spróbuj ponownie.',
          'Change not confirmed. Please retry.');
    }
  }

  Future<void> _openGame({int? post, bool add = false}) async {
    if (!await _contactAccount() || !mounted) return;
    final revision = _revision;
    if (!await ensureCommunityAccess(context) || !mounted || revision != _revision) return;
    final added = await Navigator.push(context, MaterialPageRoute(
      builder: (_) => add ? const WeldComposer() : WeldGameScreen(post:post),
    ));
    if (!mounted || revision != _revision) return;
    if (add && added == true) _confirmWeldPublication(context);
    await _load();
  }

  Future<void> _newPost() async {
    if (_account.account == null) {
      await Navigator.push(
          context, MaterialPageRoute(builder: (_) => const AccountScreen()));
      if (!mounted || _account.account == null) return;
    }
    final posted = await Navigator.push<bool>(
        context, MaterialPageRoute(builder: (_) => const BoardPostComposer()));
    if (posted == true && mounted) await _load();
  }

  @override
  Widget build(BuildContext context) {
    final tr = context.tr;
    final narrowHeader = MediaQuery.sizeOf(context).width <
        168 + MediaQuery.textScalerOf(context).scale(14) * 10.5;
    final saved = widget.section == BoardSection.saved;
    final rows = _posts
        .where((m) =>
            _visible(m) && (!saved || _matches('${m.nickname} ${m.text}')))
        .toList();
    final colors = Theme.of(context).colorScheme;
    final people = widget.section == BoardSection.people;
    final feed = widget.section == BoardSection.feed;
    final authors = {for (final post in rows.reversed) post.blockKey: post};
    final accepted = {
      for (final c in _contacts.where((c) => c.accepted)) c.authorId: c
    };
    final incoming = _contacts.where((c) => !c.accepted && !c.outgoing).length;
    final peopleRows =
        <({String name, String profession, VoidCallback open})>[];
    if (people) {
      final keys = {if (!_onlyContacts) ...authors.keys, ...accepted.keys};
      for (final id in keys) {
        final post = authors[id];
        final contact = accepted[id];
        final name = contact?.name ?? post!.nickname;
        final profession =
            post == null ? contact!.profession : _profession(post);
        final methods = post == null ? '' : _methods(post).join(' ');
        final details = post?.professionalProfile?['trade'];
        final additional = TradeField.values.map((f)=>f.value(details)).join(' ');
        if (!_matches('$name $profession $methods $additional')) continue;
        peopleRows.add((
          name: name,
          profession: profession,
          open: () => _onlyContacts || post == null
              ? _openContacts(contactId: contact!.id)
              : _author(post)
        ));
      }
      peopleRows
          .sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    }
    return Scaffold(
        appBar: workshopAppBar(context,
            // The main feed already has a full-size private feedback tile.
            feedbackId: feed ? null : 'community_board',
            title: const Text('Fitter Welder Pro'),
            actions: [
              IconButton(
                  tooltip: tr(pl: 'Powiadomienia', en: 'Notifications'),
                  icon: const Icon(Icons.notifications_none),
                  onPressed: _activity),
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
                      if (widget.sectionTabs != null) widget.sectionTabs!,
                      if (!people || widget.sectionTabs == null)
                        Wrap(
                          alignment: WrapAlignment.spaceBetween,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          spacing: 12,
                          runSpacing: 8,
                          children: [
                            Text(
                                people
                                    ? tr(pl: 'Ludzie', en: 'People')
                                    : feed
                                        ? tr(pl: 'Tablica', en: 'Board')
                                        : tr(
                                            pl: 'Zapisane wpisy',
                                            en: 'Saved posts'),
                                style:
                                    Theme.of(context).textTheme.headlineMedium),
                            if (feed)
                              FilledButton.icon(
                                  onPressed: _newPost,
                                  icon: const Icon(Icons.add),
                                  label: Text(
                                      tr(pl: 'Dodaj wpis', en: 'Create post'))),
                          ]),
                      const SizedBox(height: 14),
                      if (feed) ...[
                        _WeldTile(score:_score, play:()=>_openGame(), add:()=>_openGame(add:true)),
                        const SizedBox(height: 10),
                        const ProductFeedbackTile(),
                        const SizedBox(height: 12),
                      ],
                      if (saved &&
                          (_posts.isNotEmpty ||
                              _query.isNotEmpty ||
                              _cursor != null)) ...[
                        _searchBox(false),
                        const SizedBox(height: 12),
                      ],
                      if (saved &&
                          _query.isNotEmpty &&
                          rows.isEmpty &&
                          !_loading &&
                          !_failed)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 16),
                          child: Text(
                              tr(
                                  pl: 'Brak pasujących wpisów.',
                                  en: 'No matching posts.'),
                              textAlign: TextAlign.center),
                        ),
                      if (people) ...[
                        Card(
                            child: ListTile(
                          leading: const Icon(Icons.mail_outline),
                          title: Text(tr(pl: 'Zaproszenia', en: 'Invitations')),
                          trailing:
                              Row(mainAxisSize: MainAxisSize.min, children: [
                            if (incoming > 0)
                              Badge.count(
                                  count: incoming,
                                  backgroundColor: colors.primaryContainer,
                                  textColor: colors.onPrimaryContainer),
                            const Icon(Icons.chevron_right),
                          ]),
                          onTap: () => _openContacts(),
                        )),
                        const SizedBox(height: 12),
                        _searchBox(true),
                        const SizedBox(height: 10),
                        Wrap(spacing: 8, runSpacing: 4, children: [
                          for (final own in [false, true])
                            ChoiceChip(
                                showCheckmark: false,
                                selected: _onlyContacts == own,
                                label: Text(own
                                    ? tr(pl: 'Moje kontakty', en: 'My contacts')
                                    : tr(pl: 'Wszyscy', en: 'Everyone')),
                                onSelected: (_) async {
                                  if (own &&
                                      (!await _contactAccount() || !mounted)) {
                                    return;
                                  }
                                  if (mounted) {
                                    setState(() => _onlyContacts = own);
                                  }
                                }),
                          ActionChip(
                              label:
                                  Text(tr(pl: 'Obserwowani', en: 'Following')),
                              onPressed: () async {
                                if (!await _contactAccount() || !mounted) {
                                  return;
                                }
                                await Navigator.push(
                                    this.context,
                                    MaterialPageRoute(
                                        builder: (_) =>
                                            const TradeFollowingScreen()));
                              }),
                        ]),
                        const SizedBox(height: 10),
                        if (_contactsFailed)
                          ListTile(
                              title: Text(tr(
                                  pl: 'Nie udało się odświeżyć kontaktów.',
                                  en: 'Could not refresh contacts.')),
                              trailing: IconButton(
                                  tooltip: tr(pl: 'Ponów', en: 'Retry'),
                                  icon: const Icon(Icons.refresh),
                                  onPressed: _loadContacts)),
                        if (peopleRows.isNotEmpty)
                          Card(
                              child: Column(children: [
                            for (final (index, person)
                                in peopleRows.indexed) ...[
                              if (index > 0) const Divider(height: 1),
                              ListTile(
                                  leading: TradeAvatar(person.name),
                                  title: Text(person.name,
                                      style: Theme.of(context)
                                          .textTheme
                                          .titleMedium),
                                  subtitle: person.profession.isEmpty
                                      ? null
                                      : Text(person.profession),
                                  trailing: const Icon(Icons.chevron_right),
                                  onTap: person.open),
                            ]
                          ])),
                        if (!_loading &&
                            !_failed &&
                            !_contactsLoading &&
                            !_contactsFailed &&
                            peopleRows.isEmpty)
                          Padding(
                              padding: const EdgeInsets.all(16),
                              child: Text(_onlyContacts && _query.isEmpty
                                  ? tr(
                                      pl: 'Nie masz jeszcze kontaktów.',
                                      en: 'No contacts yet.')
                                  : tr(
                                      pl: 'Brak pasujących osób.',
                                      en: 'No matching people.'))),
                      ],
                      if (_loading || (people && _contactsLoading))
                        const LinearProgressIndicator(),
                      if (_failed)
                        ListTile(
                            title: Text(tr(
                                pl: 'Nie udało się pobrać wpisów.',
                                en: 'Could not load posts.')),
                            trailing: IconButton(
                                onPressed: () => _load(),
                                tooltip: tr(pl: 'Ponów', en: 'Retry'),
                                icon: const Icon(Icons.refresh))),
                      if (!people &&
                          !_failed &&
                          !_loading &&
                          rows.isEmpty &&
                          _query.isEmpty &&
                          _cursor == null)
                        Padding(
                            padding: const EdgeInsets.symmetric(vertical: 32),
                            child: Column(children: [
                              Icon(Icons.forum_outlined,
                                  size: 38, color: colors.primary),
                              const SizedBox(height: 12),
                              Text(
                                  tr(
                                      pl: feed
                                          ? 'Brak widocznych wpisów'
                                          : 'Brak zapisanych wpisów',
                                      en: feed
                                          ? 'No visible posts'
                                          : 'No saved posts'),
                                  style:
                                      Theme.of(context).textTheme.titleMedium),
                              const SizedBox(height: 6),
                              Text(
                                  tr(
                                      pl: feed
                                          ? 'Zadaj pytanie z warsztatu lub podziel się rozwiązaniem.'
                                          : 'Wybierz zakładkę przy wpisie na tablicy.',
                                      en: feed
                                          ? 'Ask a workshop question or share a solution.'
                                          : 'Use the bookmark button on a board post.'),
                                  textAlign: TextAlign.center)
                            ])),
                      if (!people)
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
                                          IconButton(
                                              tooltip: tr(
                                                  pl: 'Profil autora',
                                                  en: 'Author profile'),
                                              onPressed: () => _author(m),
                                              icon: _avatar(m)),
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
                                                if (!narrowHeader)
                                                  Text(
                                                      communityTimestamp(
                                                          context, m.createdAt),
                                                      style: Theme.of(context)
                                                          .textTheme
                                                          .bodySmall)
                                              ])),
                                          IconButton(
                                              onPressed: _saving
                                                  ? null
                                                  : () => _bookmark(m),
                                              tooltip: _saved.contains(m.id)
                                                  ? tr(
                                                      pl: 'Usuń z zapisanych',
                                                      en: 'Remove bookmark')
                                                  : tr(
                                                      pl: 'Zapisz wpis',
                                                      en: 'Save post'),
                                              icon: Icon(_saved.contains(m.id)
                                                  ? Icons.bookmark
                                                  : Icons.bookmark_border)),
                                          PopupMenuButton<String>(
                                              key: ValueKey('board-actions-${m.id}'),
                                              onSelected: (v) => _action(m, v),
                                              itemBuilder: (_) => [
                                                    if (m.text.trim().isNotEmpty)
                                                      PopupMenuItem(
                                                          value: 'translate',
                                                          child: Text(tr(
                                                              pl: 'Przetłumacz terminy',
                                                              en: 'Translate terms'))),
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
                                        if (narrowHeader)
                                          Text(
                                              communityTimestamp(
                                                  context, m.createdAt),
                                              style: Theme.of(context)
                                                  .textTheme
                                                  .bodySmall),
                                        if (m.isQuestion)
                                          Padding(
                                            padding: const EdgeInsets.symmetric(vertical: 6),
                                            child: Text(
                                              m.answered
                                                  ? tr(pl: 'Pytanie · wybrano odpowiedź', en: 'Question · answer selected')
                                                  : tr(pl: 'Pytanie', en: 'Question'),
                                              style: Theme.of(context).textTheme.labelLarge?.copyWith(
                                                  color: Theme.of(context).colorScheme.primary),
                                            ),
                                          ),
                                        if (m.hasPhoto) _BoardPhoto(m.id),
                                        if (m.isWeld)
                                          TextButton.icon(
                                            onPressed: () => _openGame(post:m.id),
                                            icon: const Icon(Icons.bolt_rounded),
                                            label: Text([tr(pl:'Ile amperów?', en:'Guess the amps'), if(m.text!='⚡') m.text].join(' · ')))
                                        else if (m.text.isNotEmpty)
                                          Padding(
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                      vertical: 12),
                                              child: SelectableText(m.text)),
                                        const Divider(height: 1),
                                        Wrap(spacing: 4, children: [
                                          TextButton.icon(
                                              onPressed:
                                                  _changing.contains(m.id)
                                                      ? null
                                                      : () => _like(m),
                                              icon: Icon(
                                                  m.liked
                                                      ? Icons.favorite
                                                      : Icons.favorite_border,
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
                      if (_cursor != null && (!people || !_onlyContacts)) ...[
                        if (_failedOlder)
                          Text(
                              tr(
                                  pl: 'Nie udało się pobrać starszych wpisów.',
                                  en: 'Could not load older posts.'),
                              textAlign: TextAlign.center)
                        else if (_query.isNotEmpty)
                          Text(
                              tr(
                                  pl: 'Wyszukiwanie obejmuje pobrane wpisy.',
                                  en: 'Search covers loaded posts.'),
                              textAlign: TextAlign.center)
                        else if (rows.isEmpty && !people && !_loading)
                          Text(tr(
                              pl: 'Nie ma widocznych wpisów na tej stronie.',
                              en: 'No visible posts on this page.')),
                        OutlinedButton(
                            onPressed:
                                _loading ? null : () => _load(older: true),
                            child: Text(_failedOlder
                                ? tr(
                                    pl: 'Ponów pobieranie', en: 'Retry loading')
                                : _query.isNotEmpty
                                    ? tr(
                                        pl: 'Przeszukaj starsze wpisy',
                                        en: 'Search older posts')
                                    : tr(
                                        pl: 'Starsze wpisy',
                                        en: 'Older posts'))),
                      ]
                    ]))));
  }
}

// The preview is a separate route and can outlive the card or private draft.
// Capture the session before navigation so the preview cannot follow a login.
Future<void> _inspectBoardPhoto(BuildContext context, Widget photo) {
  final session = LocalRecordSession.capture();
  // Clear the field itself before navigation. Unfocusing its route scope
  // lets Android reopen the keypad over the actions when the photo closes.
  FocusManager.instance.primaryFocus?.unfocus();
  return Navigator.of(context).push<void>(MaterialPageRoute(
      fullscreenDialog: true,
      builder: (context) => ListenableBuilder(
          listenable: session.account,
          builder: (context, _) => session.isCurrent
              ? _BoardPhotoPreview(photo)
              : Scaffold(
                  appBar: AppBar(leading: const CloseButton()),
                  body: Center(
                      child: Padding(
                          padding: const EdgeInsets.all(24),
                          child: Text(context.tr(
                              pl: 'Konto się zmieniło. Wróć do tablicy.',
                              en: 'Account changed. Return to the board.'))))))));
}

class _BoardPhotoPreview extends StatefulWidget {
  const _BoardPhotoPreview(this.photo);
  final Widget photo;
  @override
  State<_BoardPhotoPreview> createState() => _BoardPhotoPreviewState();
}

class _BoardPhotoPreviewState extends State<_BoardPhotoPreview> {
  final transform = TransformationController();
  final viewport = GlobalKey();
  Offset point = Offset.zero;

  void zoom(Offset focus, double scale) {
    final matrix = Matrix4.identity();
    if (scale > 1) {
      matrix
        ..translateByDouble(focus.dx * (1 - scale), focus.dy * (1 - scale), 0, 1)
        ..scaleByDouble(scale, scale, 1, 1);
    }
    transform.value = matrix;
  }

  void enlarge() {
    final size = viewport.currentContext?.size;
    if (size == null) return;
    final centre = size.center(Offset.zero);
    final scale = transform.value.getMaxScaleOnAxis();
    final factor = math.min(2.0, 6 / scale);
    // Enlarge around the currently visible centre, including after panning.
    transform.value = (Matrix4.identity()
          ..translateByDouble(centre.dx * (1 - factor), centre.dy * (1 - factor), 0, 1)
          ..scaleByDouble(factor, factor, 1, 1))
        * transform.value;
  }

  @override
  void dispose() {
    transform.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final tr = context.tr;
    return Scaffold(
        backgroundColor: Colors.black,
        appBar: AppBar(
            leading: const CloseButton(),
            title: Text(tr(pl: 'Zdjęcie', en: 'Photo')),
            actions: [
              IconButton(
                  key: const Key('board-photo-zoom'),
                  tooltip: tr(pl: 'Powiększ', en: 'Zoom in'),
                  onPressed: enlarge,
                  icon: const Icon(Icons.zoom_in)),
              IconButton(
                  key: const Key('board-photo-fit'),
                  tooltip: tr(pl: 'Całe zdjęcie', en: 'Fit photo'),
                  onPressed: () => transform.value = Matrix4.identity(),
                  icon: const Icon(Icons.fit_screen_outlined))
            ]),
        body: SafeArea(
            child: GestureDetector(
                key: viewport,
                onDoubleTapDown: (tap) => point = tap.localPosition,
                onDoubleTap: () => zoom(point, transform.value.getMaxScaleOnAxis() > 1.01 ? 1 : 2.5),
                child: InteractiveViewer(
                    key: const Key('board-photo-view'),
                    transformationController: transform,
                    maxScale: 6,
                    child: SizedBox.expand(child: widget.photo)))));
  }
}

class _BoardPhoto extends StatelessWidget {
  const _BoardPhoto(this.id, {super.key, this.full = false, this.onReady, this.retry});
  final bool full;
  final VoidCallback? onReady, retry;
  final int id;
  @override
  Widget build(BuildContext context) {
    final tr = context.tr;
    final label = tr(pl: 'Zdjęcie we wpisie', en: 'Post photo');
    final url = '${BackendConfig.baseUrl}/api/fitter/chat/board/$id/photo';
    Widget photo({bool preview = false}) => Image.network(url,
        fit: full || preview ? BoxFit.contain : BoxFit.cover,
        semanticLabel: label,
        frameBuilder: preview ? null : (_, child, frame, __) {
          if (frame == null) return const Center(child: CircularProgressIndicator());
          if (onReady != null) {
            WidgetsBinding.instance.addPostFrameCallback((_) => onReady!());
          }
          return Semantics(
              button: true,
              label: tr(pl: 'Powiększ zdjęcie', en: 'Enlarge photo'),
              child: InkWell(
                  onTap: () => _inspectBoardPhoto(context, photo(preview: true)),
                  child: child));
        },
        errorBuilder: (_, __, ___) => Center(child: Material(
            borderRadius: BorderRadius.circular(12),
            child: retry == null || preview
                ? Padding(padding: const EdgeInsets.all(8),
                    child: Text(tr(pl: 'Zdjęcie niedostępne', en: 'Photo unavailable')))
                : TextButton.icon(onPressed: retry, icon: const Icon(Icons.refresh),
                    label: Text(tr(pl: 'Wczytaj zdjęcie ponownie', en: 'Retry photo'))))));
    return Padding(
        padding: const EdgeInsets.only(top: 8, bottom: 8),
        child: ClipRRect(
            borderRadius: BorderRadius.circular(14),
            child: AspectRatio(aspectRatio: full ? 1.45 : 1.65, child: photo())));
  }
}

class BoardPostComposer extends StatefulWidget {
  const BoardPostComposer({
    super.key,
    this.choosePhoto = pickBoardPhoto,
    this.capturePhoto = takeBoardPhoto,
  });
  final Future<Uint8List?> Function() choosePhoto;
  final Future<Uint8List?> Function() capturePhoto;
  @override
  State<BoardPostComposer> createState() => _BoardPostComposerState();
}

class _BoardPostComposerState extends State<BoardPostComposer> {
  final text = TextEditingController();
  String? key, sentText, error;
  Uint8List? photo;
  bool busy = false;
  late final AccountService _account;
  late final int revision;
  bool _loading = true, _choosingExit = false, _stale = false;
  LocalRecordOwner? _owner;
  BoardPostDraft? _saved;
  bool _isQuestion = false;
  DamagedBoardDraft? _damaged;
  bool _recoveryFailed = false;
  Uint8List? _unreadablePhoto;
  bool get _current =>
      identical(_account, AccountService.instance) &&
      _account.sessionRevision == revision;
  bool get _hasContent => text.text.trim().isNotEmpty || photo != null;
  bool get _unchanged => _saved == null
      ? !_hasContent
      : _saved!.isQuestion == _isQuestion &&
          _saved!.text == text.text && identical(_saved!.photo, photo);

  @override
  void initState() {
    super.initState();
    _account = AccountService.instance;
    revision = _account.sessionRevision;
    _account.addListener(_identityChanged);
    unawaited(_restoreDraft());
  }

  @override
  void dispose() {
    _account.removeListener(_identityChanged);
    text.dispose();
    super.dispose();
  }

  void _identityChanged() {
    if (mounted && !_current) setState(() {});
  }

  Future<void> _restoreDraft() async {
    try {
      final owner = await LocalRecordOwner.capture();
      final draft = await BoardPostDraft.read(owner);
      if (!mounted || !_current || !owner.isCurrent) return;
      _owner = owner;
      _saved = draft;
      _isQuestion = draft?.isQuestion ?? false;
      _damaged = null;
      _stale = false;
      error = null;
      if (draft == null) {
        text.clear();
        photo = null;
        key = null;
        sentText = null;
      } else {
        text.text = draft.text;
        photo = draft.photo;
        key = draft.requestId;
        sentText = draft.text.trim();
      }
    } on DamagedBoardDraft catch (damage) {
      if (!mounted || !_current) return;
      _damaged = damage;
      _recoveryFailed = false;
    } catch (_) {
      if (!mounted || !_current) return;
      if (_damaged != null) {
        _recoveryFailed = true;
        return;
      }
      error = context.tr(
        pl: 'Nie udało się odczytać szkicu. Możesz napisać nowy wpis.',
        en: 'Could not load the draft. You can still write a new post.',
      );
    } finally {
      if (mounted && _current) setState(() => _loading = false);
    }
  }

  Future<void> _resolveDamage({bool? recover}) async {
    final damaged = _damaged;
    if (busy || _loading || !_current || damaged == null) return;
    setState(() => busy = true);
    try {
      if (recover == true) {
        await damaged.recover(ChatService.newIdempotencyKey());
      } else if (recover == false) {
        await damaged.discard();
      }
      if (mounted && _current) await _restoreDraft();
    } catch (_) {
      if (mounted && _current) setState(() => _recoveryFailed = true);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> _reloadSaved() async {
    if (busy || _loading || !_current || !_unchanged || !_stale) return;
    setState(() => _loading = true);
    await _restoreDraft();
  }

  String _requestId() {
    final value = text.text.trim();
    if (key == null || sentText != value) {
      key = ChatService.newIdempotencyKey();
      sentText = value;
    }
    return key!;
  }

  Future<void> _keepDraft() async {
    final owner = _owner ?? await LocalRecordOwner.capture();
    if (!_current) throw StateError('session');
    final draft = BoardPostDraft(
      text: text.text,
      photo: photo,
      requestId: _requestId(),
      isQuestion: _isQuestion,
    );
    await BoardPostDraft.replace(owner, _saved, draft);
    owner.requireCurrent();
    _owner = owner;
    _saved = draft;
  }

  Future<void> _saveAndClose() async {
    if (busy || !_current || !_hasContent || _unchanged) return;
    FocusScope.of(context).unfocus();
    setState(() => busy = true);
    try {
      await _keepDraft();
      if (mounted && _current) Navigator.pop(context);
    } catch (_) {
      if (mounted && _current) {
        setState(() => error = context.tr(
              pl: 'Nie zapisano szkicu. Treść pozostaje w edytorze.',
              en: 'Draft not saved. Your content is still in the editor.',
            ));
      }
    } finally {
      if (mounted && _current) setState(() => busy = false);
    }
  }

  Future<void> _close({bool discardSaved = false}) async {
    if (_choosingExit || (busy || _loading) && _current) return;
    if (!_current || _unchanged && !discardSaved) {
      Navigator.pop(context);
      return;
    }
    FocusScope.of(context).unfocus();
    final editing = _saved != null && !discardSaved;
    _choosingExit = true;
    try {
      final choice = await showDialog<String>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(
            discardSaved
                ? ctx.tr(pl: 'Usunąć szkic?', en: 'Delete this draft?')
                : editing
                    ? ctx.tr(pl: 'Zamknąć szkic?', en: 'Close this draft?')
                    : ctx.tr(pl: 'Zamknąć wpis?', en: 'Close this post?'),
          ),
          content: Text(
            discardSaved
                ? ctx.tr(
                    pl: 'Usuniesz z tego urządzenia treść szkicu i wybrane zdjęcie.',
                    en: 'This will remove the draft and its photo from this device.',
                  )
                : editing
                    ? ctx.tr(
                        pl: 'Jeśli odrzucisz zmiany, zachowasz poprzednią wersję szkicu.',
                        en: 'Discarding changes keeps the last saved version of this draft.',
                      )
                    : ctx.tr(
                        pl: 'Szkic zachowa treść i zdjęcie na tym urządzeniu.',
                        en: 'A draft keeps your text and photo on this device.',
                      ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text(ctx.tr(pl: 'Wróć do edycji', en: 'Keep editing')),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx, 'discard'),
              child: Text(
                discardSaved
                    ? ctx.tr(pl: 'Usuń szkic', en: 'Delete draft')
                    : editing
                        ? ctx.tr(pl: 'Odrzuć zmiany', en: 'Discard changes')
                        : ctx.tr(pl: 'Odrzuć', en: 'Discard'),
              ),
            ),
            if (_hasContent && !discardSaved)
              FilledButton(
                onPressed: () => Navigator.pop(ctx, 'keep'),
                child: Text(editing
                    ? ctx.tr(pl: 'Zapisz zmiany', en: 'Save changes')
                    : ctx.tr(pl: 'Zachowaj szkic', en: 'Keep draft')),
              ),
          ],
        ),
      );
      if (!mounted || !_current || choice == null) return;
      if (choice == 'keep') {
        await _saveAndClose();
        return;
      }
      // Only a confirmed trash action may remove the saved version.
      if (discardSaved && _saved != null) {
        setState(() => busy = true);
        await BoardPostDraft.replace(_owner!, _saved, null);
      }
      if (mounted && _current) Navigator.pop(context);
    } catch (_) {
      if (mounted && _current) {
        setState(
          () => error = context.tr(
            pl: 'Nie udało się zmienić zapisanego szkicu. Treść pozostaje w edytorze.',
            en: 'Could not update the saved draft. Your content is still in the editor.',
          ),
        );
      }
    } finally {
      _choosingExit = false;
      if (mounted && _current) setState(() => busy = false);
    }
  }

  Future<void> pickPhoto({bool camera = false}) async {
    if (busy || !_current || _loading) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final data =
          await (camera ? widget.capturePhoto() : widget.choosePhoto());
      if (data == null) return;
      if (mounted && _current) {
        setState(() {
          photo = data;
          key = null;
        });
      }
    } catch (_) {
      if (mounted && _current) {
        setState(() {
          error = camera
              ? context.tr(
                  pl:
                      'Nie udało się zrobić zdjęcia. Możesz wybrać zdjęcie z galerii.',
                  en:
                      'Could not take a photo. You can choose one from the gallery.')
              : context.tr(
                  pl: 'Nie udało się otworzyć zdjęcia. Wybierz inny plik.',
                  en: 'Could not open this photo. Choose another file.');
        });
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> send() async {
    if (busy || !_current || _loading) return;
    FocusScope.of(context).unfocus();
    final value = text.text.trim();
    if (photo != null && identical(photo, _unreadablePhoto)) {
      setState(() => error = context.tr(
            pl: 'Usuń zdjęcie lub wybierz inne przed publikacją.',
            en: 'Remove or replace the photo before publishing.',
          ));
      return;
    }
    if (value.isEmpty && _isQuestion) {
      setState(() => error = context.tr(
            pl: 'Wpisz pytanie, nawet jeśli dodajesz zdjęcie.',
            en: 'Write your question, even with a photo.',
          ));
      return;
    }
    if (value.isEmpty && photo == null) {
      setState(() => error = context.tr(
            pl: 'Dodaj zdjęcie lub wpisz treść.',
            en: 'Add a photo or write a post.',
          ));
      return;
    }
    if (value.length > 400) {
      setState(() => error = context.tr(
            pl: 'Skróć wpis do 400 znaków. Niektóre emoji liczą się jako kilka znaków.',
            en: 'Shorten the post to 400 characters. Some emoji count as multiple characters.',
          ));
      return;
    }
    if (ContentFilter.isObjectionable(value)) {
      setState(() => error = context.tr(
            pl: 'Usuń obraźliwe słowa przed publikacją.',
            en: 'Remove offensive language before publishing.',
          ));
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
      final id = _requestId();
      final saved = _saved;
      if (saved != null) {
        try {
          if (_unchanged) {
            if (!await saved.isSaved(_owner!)) {
              if (mounted && _current) {
                setState(() {
                  _stale = true;
                  error = context.tr(
                    pl: 'Szkic zmieniono lub usunięto. Wpis nie został wysłany.',
                    en: 'Draft changed or deleted. The post was not sent.',
                  );
                });
              }
              return;
            }
          } else {
            await _keepDraft();
          }
        } catch (_) {
          if (mounted && _current) {
            setState(() => error = context.tr(
                  pl: 'Nie zapisano zmian w szkicu. Wpis nie został wysłany.',
                  en: 'Draft changes could not be saved. The post was not sent.',
                ));
          }
          return;
        }
      }
      if (!mounted || !_current) return;
      await ChatService.instance.postMessage(
        room: 'board',
        text: value,
        photo: photo,
        idempotencyKey: id,
        isQuestion: _isQuestion,
      );
      if (!mounted || !_current) return;
      if (_saved != null) {
        try {
          await BoardPostDraft.replace(_owner!, _saved, null);
        } catch (_) {
          if (mounted && _current) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text(
                  context.tr(
                    pl: 'Wpis opublikowany. Nie udało się usunąć lokalnego szkicu.',
                    en: 'Post published. Could not remove the local draft.',
                  ),
                ),
              ),
            );
          }
        }
      }
      if (mounted && _current) Navigator.pop(context, true);
    } catch (e) {
      if (!mounted || !_current) return;
      final tr = context.tr;
      setState(() {
        if (_isQuestion && e is ApiException && e.statusCode == 404) {
          error = tr(
            pl: 'Ten serwer nie obsługuje jeszcze pytań. Możesz zapisać szkic.',
            en: 'This server does not support questions yet. You can save a draft.',
          );
          return;
        }
        error = switch (classifyChatError(e)) {
          ChatFailure.rateLimited => tr(
              pl: 'Limit publikacji. Odczekaj chwilę i spróbuj ponownie.',
              en: 'Posting limit reached. Wait a moment and try again.'),
          ChatFailure.rejected => tr(
              pl: 'Nie potwierdzono publikacji. Sprawdź treść i załącznik.',
              en: 'Publication not confirmed. Check the text and attachment.'),
          ChatFailure.accountRequired => tr(
              pl: 'Zaloguj się ponownie, aby opublikować wpis.',
              en: 'Sign in again to publish your post.'),
          ChatFailure.installSecret => tr(
              pl: 'Nie rozpoznano urządzenia. Zapisz szkic i uruchom aplikację ponownie.',
              en: 'Device not recognized. Save your draft and restart the app.'),
          ChatFailure.offline || ChatFailure.server => tr(
              pl: 'Nie potwierdzono publikacji. Sprawdź połączenie i spróbuj ponownie.',
              en: 'Publication not confirmed. Check your connection and try again.'),
        };
      });
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Widget _postError(BuildContext context, double height) {
    final colors = Theme.of(context).colorScheme;
    // In landscape with the keyboard up, show the error in the action bar.
    // The close button restores the actions without discarding the draft.
    return ColoredBox(
      color: colors.errorContainer,
      child: SafeArea(
        top: false,
        bottom: height < 210,
        child: Padding(
          padding: const EdgeInsets.only(left: 16, right: 4),
          child: Row(children: [
            Expanded(
              child: ConstrainedBox(
                constraints: BoxConstraints(maxHeight: height * .6),
                child: SingleChildScrollView(
                  primary: false,
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Semantics(
                    liveRegion: true,
                    child: Text(error!,
                        style: TextStyle(
                            color: colors.onErrorContainer, fontSize: 13)),
                  ),
                ),
              ),
            ),
            IconButton(
              tooltip:
                  context.tr(pl: 'Zamknij komunikat', en: 'Dismiss message'),
              icon: const Icon(Icons.close),
              color: colors.onErrorContainer,
              onPressed: () => setState(() => error = null),
            ),
          ]),
        ),
      ),
    );
  }

  Widget _postActions(BuildContext context) {
    final tr = context.tr;
    final save = tr(pl: 'Zapisz szkic', en: 'Save draft');
    final publish = tr(pl: 'Opublikuj', en: 'Publish');
    return LayoutBuilder(builder: (context, constraints) {
      final compact = constraints.maxWidth <
          24 * MediaQuery.textScalerOf(context).scale(14);
      const style = ButtonStyle(
        minimumSize: WidgetStatePropertyAll(Size(48, 48)),
        padding: WidgetStatePropertyAll(EdgeInsets.all(8)),
      );
      if (_stale && _unchanged) {
        return FilledButton.icon(
          onPressed: busy || _loading ? null : _reloadSaved,
          style: style,
          icon: const Icon(Icons.refresh),
          label: Text(tr(pl: 'Wczytaj ponownie', en: 'Reload draft')),
        );
      }
      return Row(children: [
        Expanded(
          flex: compact ? 4 : 5,
          child: ValueListenableBuilder<TextEditingValue>(
            valueListenable: text,
            builder: (_, __, ___) {
              final action =
                  busy || !_hasContent || _unchanged ? null : _saveAndClose;
              return compact
                  ? Tooltip(
                      message: save,
                      child: OutlinedButton(
                        onPressed: action,
                        style: style,
                        child: Text(tr(pl: 'Zapisz', en: 'Save')),
                      ),
                    )
                  : OutlinedButton.icon(
                      onPressed: action,
                      style: style,
                      icon: const Icon(Icons.save_outlined, size: 18),
                      label: Text(save),
                    );
            },
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          flex: 5,
          child: FilledButton.icon(
            onPressed: busy ? null : send,
            style: style,
            icon: const Icon(Icons.send_outlined, size: 18),
            label: Text(publish),
          ),
        ),
      ]);
    });
  }

  @override
  Widget build(BuildContext context) {
    final tr = context.tr;
    if (!_current) {
      return Scaffold(
        appBar: workshopAppBar(
          context,
          title: Text(tr(pl: 'Nowy wpis', en: 'New post')),
        ),
        body: Center(
          child: Text(
            tr(
              pl: 'Zmieniono konto. Otwórz wpis z tablicy.',
              en: 'Account changed. Open the composer from the board.',
            ),
          ),
        ),
      );
    }
    final damaged = _damaged;
    if (damaged != null) {
      return BoardDraftRecovery(
        key: ObjectKey(damaged),
        draft: damaged,
        busy: busy,
        failed: _recoveryFailed,
        onPhotoError: () {
          if (mounted && _current && identical(damaged, _damaged)) {
            setState(() => _damaged = damaged.withoutPhoto());
          }
        },
        onRecover: () => _resolveDamage(recover: true),
        onDelete: () => _resolveDamage(recover: false),
        onReload: () => _resolveDamage(),
      );
    }
    return PopScope<Object?>(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) unawaited(_close());
      },
      child: Scaffold(
        appBar: workshopAppBar(
          context,
          feedbackId: 'community_board',
          actions: _saved == null || _loading || _stale
              ? null
              : [
                  IconButton(
                    tooltip: tr(pl: 'Usuń szkic', en: 'Delete draft'),
                    onPressed: busy ? null : () => _close(discardSaved: true),
                    icon: const Icon(Icons.delete_outline),
                  ),
                ],
          title: Text(
            _saved == null
                ? tr(pl: 'Nowy wpis', en: 'New post')
                : tr(pl: 'Szkic wpisu', en: 'Post draft'),
          ),
        ),
        body: _loading
            ? const Center(child: CircularProgressIndicator())
            : WorkspaceBody(
                maxWidth: 660,
                child: LayoutBuilder(builder: (context, bounds) {
                  final short = bounds.maxHeight < 210;
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Expanded(
                        child: ListView(
                          padding: EdgeInsets.symmetric(
                            horizontal: 20,
                            vertical: short ? 2 : 20,
                          ),
                          children: [
                            if (short)
                              const SizedBox.shrink()
                            else
                              Text(
                                _saved == null
                                    ? tr(
                                        pl: 'Przy wpisie będzie widoczny podpis z Twojego konta.',
                                        en: 'This public post will show your profile name.',
                                      )
                                    : tr(
                                        pl: 'Szkic na tym urządzeniu. Po publikacji będzie widoczny podpis z Twojego konta.',
                                        en: 'Draft on this device. Your published post will show your profile name.',
                                      ),
                              ),
                            if (!short || _isQuestion)
                              CheckboxListTile(
                                contentPadding: EdgeInsets.zero,
                                controlAffinity: ListTileControlAffinity.leading,
                                value: _isQuestion,
                                title: Text(tr(pl: 'Zadaj pytanie', en: 'Ask a question')),
                                subtitle: _isQuestion && !short
                                    ? Text(tr(
                                        pl: 'W komentarzach możesz wybrać pomocną odpowiedź.',
                                        en: 'You can choose a helpful reply in the comments.',
                                      ))
                                    : null,
                                onChanged: busy || _stale ? null : (value) => setState(() {
                                  _isQuestion = value == true;
                                  key = null;
                                  error = null;
                                }),
                              ),
                            SizedBox(height: short ? 0 : 8),
                            TextField(
                              controller: text,
                              enabled: !busy,
                              readOnly: _stale,
                              maxLength: 400,
                              maxLengthEnforcement: MaxLengthEnforcement.none,
                              buildCounter: _messageCounter(text, showFrom: short ? 350 : 0),
                              onChanged: (_) {
                                if (error != null) setState(() => error = null);
                              },
                              minLines: short ? 1 : photo != null ? 2 : 4,
                              maxLines: 9,
                              decoration: short
                                  ? InputDecoration.collapsed(
                                      hintText: tr(
                                          pl: 'Treść wpisu', en: 'Post text'),
                                    )
                                  : InputDecoration(
                                      labelText: _isQuestion
                                          ? tr(pl: 'Pytanie', en: 'Question')
                                          : tr(pl: 'Treść wpisu', en: 'Post text'),
                                      alignLabelWithHint: true,
                                      hintText: tr(
                                        pl: 'Opisz problem. Przy pytaniu o spoinę podaj metodę, materiał i grubość.',
                                        en: 'Describe the issue. For a weld, include the process, material and thickness.',
                                      ),
                                    ),
                            ),
                            if (photo != null) ...[
                              ClipRRect(
                                borderRadius: BorderRadius.circular(12),
                                child: Image.memory(
                                  photo!,
                                  height: 150,
                                  fit: BoxFit.contain,
                                  errorBuilder: (context, _, __) {
                                    _unreadablePhoto = photo;
                                    return Text(tr(
                                      pl: 'Nie udało się odczytać zdjęcia.',
                                      en: 'Could not read the photo.',
                                    ));
                                  },
                                ),
                              ),
                            ],
                            if (!_stale && photo != null)
                              TextButton.icon(
                                onPressed: busy
                                    ? null
                                    : () => setState(() {
                                          photo = null;
                                          key = null;
                                          error = null;
                                        }),
                                icon: const Icon(Icons.delete_outline),
                                label: Text(
                                    tr(pl: 'Usuń zdjęcie', en: 'Remove photo')),
                              ),
                            if (!_stale && canTakeBoardPhoto) ...[
                              OutlinedButton.icon(
                                onPressed:
                                    busy ? null : () => pickPhoto(camera: true),
                                icon: const Icon(Icons.photo_camera_outlined),
                                label: Text(
                                    tr(pl: 'Zrób zdjęcie', en: 'Take photo')),
                              ),
                              const SizedBox(height: 8),
                            ],
                            if (!_stale)
                              OutlinedButton.icon(
                                onPressed: busy ? null : () => pickPhoto(),
                                icon: const Icon(
                                    Icons.add_photo_alternate_outlined),
                                label: Text(
                                  photo == null
                                      ? tr(
                                          pl: 'Wybierz zdjęcie',
                                          en: 'Choose photo')
                                      : tr(
                                          pl: 'Wybierz inne zdjęcie',
                                          en: 'Choose another photo'),
                                ),
                              ),
                          ],
                        ),
                      ),
                      if (error != null) _postError(context, bounds.maxHeight),
                      if (error == null || !short)
                        SafeArea(
                          top: false,
                          child: Padding(
                            padding: short
                                ? const EdgeInsets.symmetric(horizontal: 20)
                                : const EdgeInsets.fromLTRB(20, 6, 20, 8),
                            child: _postActions(context),
                          ),
                        ),
                    ],
                  );
                }),
              ),
      ),
    );
  }
}
