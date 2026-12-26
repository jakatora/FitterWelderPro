part of 'chat_screen.dart';

void _confirmWeldPublication(BuildContext context) {
  ScaffoldMessenger.of(context).showSnackBar(SnackBar(
    content: Text(context.tr(
        pl: 'Zagadka jest już na tablicy.',
        en: 'Your challenge is on the board.')),
  ));
}

class _WeldTile extends StatelessWidget {
  const _WeldTile({required this.score, required this.play, required this.add});
  final CommunityScore? score;
  final VoidCallback play, add;
  @override
  Widget build(BuildContext context) {
    final tr = context.tr, theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Material(
        color: colors.primaryContainer,
        borderRadius: BorderRadius.circular(20),
        clipBehavior: Clip.antiAlias,
        child: Row(children: [
          Expanded(
              child: InkWell(
                  key: const Key('weld-play'),
                  onTap: play,
                  child: Padding(
                      padding: const EdgeInsets.fromLTRB(12, 14, 4, 14),
                      child: Row(children: [
                        CircleAvatar(
                            backgroundColor: colors.primary,
                            foregroundColor: colors.onPrimary,
                            child: const Icon(Icons.bolt_rounded, size: 29)),
                        const SizedBox(width: 10),
                        Expanded(
                            child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                              Text(tr(pl: 'Ile amperów?', en: 'Guess the amps'),
                                  style: theme.textTheme.titleMedium?.copyWith(
                                      fontWeight: FontWeight.w800,
                                      color: colors.onPrimaryContainer)),
                              Text(
                                  score == null
                                      ? tr(
                                          pl: 'Zgadnij po spoinie',
                                          en: 'Read the weld')
                                      : tr(
                                          pl: 'Zagraj  ·  ${score!.total} pkt',
                                          en: 'Play  ·  ${score!.total} pts'),
                                  style: theme.textTheme.bodyMedium?.copyWith(
                                      color: colors.onPrimaryContainer))
                            ]))
                      ])))),
          IconButton.filled(
              key: const Key('weld-add'),
              tooltip: tr(pl: 'Dodaj zagadkę', en: 'Add challenge'),
              onPressed: add,
              icon: const Icon(Icons.add_a_photo_outlined)),
          const SizedBox(width: 8)
        ]));
  }
}

mixin _GameSession<T extends StatefulWidget> on State<T> {
  final account = AccountService.instance;
  late final int revision;
  bool get current =>
      mounted &&
      identical(account, AccountService.instance) &&
      account.sessionRevision == revision &&
      account.account != null;
  @override
  void initState() {
    super.initState();
    revision = account.sessionRevision;
    account.addListener(_changed);
  }

  void _changed() {
    if (mounted && !current) setState(() {});
  }

  @override
  void dispose() {
    account.removeListener(_changed);
    super.dispose();
  }

  Widget expired() => Scaffold(
      appBar: AppBar(),
      body: Center(
          child: Text(context.tr(
              pl: 'Konto się zmieniło. Wróć do tablicy.',
              en: 'Account changed. Return to the board.'))));
}

class WeldGameScreen extends StatefulWidget {
  const WeldGameScreen({super.key, this.post});
  final int? post;
  @override
  State<WeldGameScreen> createState() => _WeldGameState();
}

class _WeldGameState extends State<WeldGameScreen> with _GameSession {
  final chat = ChatService.instance;
  final rounds = <WeldRound>[];
  CommunityScore? score;
  int? next, selected;
  String view = 'pending';
  bool loading = false, failed = false, missing = false;
  int generation = 0;
  @override
  void initState() {
    super.initState();
    selected = widget.post;
    if (current) _load();
  }

  bool visible(ChatMessage m) =>
      !BlockedUsers.instance.isBlockedAny([m.authorId, m.deviceId]) &&
      !ReportedMessages.instance.isReported(m.id);
  Future<void> _load({bool older = false}) async {
    if (!current || (older && (loading || next == null))) return;
    final req = ++generation;
    setState(() {
      if (!older) {
        rounds.clear();
        next = null;
      }
      loading = true;
      failed = missing = false;
    });
    try {
      await Future.wait(
          [BlockedUsers.instance.load(), ReportedMessages.instance.load()]);
      if (!current || req != generation) return;
      final data = await chat.welds(
          post: selected, before: next, view: selected == null ? view : null);
      if (!current || req != generation) return;
      setState(() {
        score = data.score;
        next = data.next;
        rounds.addAll(data.items.where((r) => visible(r.post)));
        missing = selected != null && rounds.isEmpty;
      });
    } catch (e) {
      if (current && req == generation) {
        setState(() {
          failed = true;
          missing =
              selected != null && e is ApiException && e.statusCode == 404;
        });
      }
    } finally {
      if (current && req == generation) setState(() => loading = false);
    }
  }

  Future<void> _add() async {
    final added = await Navigator.push<bool>(
        context, MaterialPageRoute(builder: (_) => const WeldComposer()));
    if (!mounted || !current || added != true) return;
    _confirmWeldPublication(context);
    view = 'mine';
    selected = null;
    await _load();
  }

  Future<void> _action(ChatMessage m, String action) async {
    final tr = context.tr;
    final ok = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
                scrollable: true,
                title: Text(switch (action) {
                  'delete' => tr(
                      pl: 'Usunąć zagadkę, komentarze i zdobyte za nią punkty?',
                      en: 'Delete the challenge, comments and points earned on it?'),
                  'block' =>
                    tr(pl: 'Zablokować tego autora?', en: 'Block this author?'),
                  _ => tr(
                      pl: 'Zgłosić zdjęcie do moderacji?',
                      en: 'Report this photo to moderation?')
                }),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(c, false),
                      child: Text(tr(pl: 'Anuluj', en: 'Cancel'))),
                  FilledButton(
                      onPressed: () => Navigator.pop(c, true),
                      child: Text(tr(pl: 'Potwierdź', en: 'Confirm')))
                ]));
    if (!current || ok != true) return;
    try {
      var saved = true;
      if (action == 'delete') {
        await chat.deletePost(m.id);
      } else if (action == 'block') {
        saved = await BlockedUsers.instance.block(m.blockKey, m.nickname);
      } else {
        await chat.report(m.id);
        if (!current) return;
        saved = await ReportedMessages.instance.add(m.id);
      }
      if (!mounted || !current) return;
      if (!saved) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(tr(
                pl: 'Ukryto tylko na czas tej sesji.',
                en: 'Hidden only for this session.'))));
      }
      selected = null;
      await _load();
    } catch (_) {
      if (mounted && current) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(tr(
                pl: 'Zmiana niepotwierdzona. Spróbuj ponownie.',
                en: 'Change not confirmed. Try again.'))));
      }
    }
  }

  Widget _points() {
    final tr = context.tr, colors = Theme.of(context).colorScheme;
    final s = score;
    return Material(
        borderRadius: BorderRadius.circular(16),
        color: colors.primaryContainer,
        child: ExpansionTile(
            key: const Key('weld-rules'),
            shape: const Border(),
            collapsedShape: const Border(),
            iconColor: colors.onPrimaryContainer,
            collapsedIconColor: colors.onPrimaryContainer,
            textColor: colors.onPrimaryContainer,
            collapsedTextColor: colors.onPrimaryContainer,
            title: Text(s == null
                ? tr(pl: 'Zasady gry', en: 'Game rules')
                : tr(
                    pl: 'Moje punkty · ${s.total}',
                    en: 'My points · ${s.total}')),
            subtitle: Text(
                s == null || s.played == 0
                    ? tr(pl: 'Jak zdobyć punkty?', en: 'How to earn points')
                    : tr(
                        pl: 'W punkt · ${s.exact}/${s.played}',
                        en: 'Spot on · ${s.exact}/${s.played}'),
                style: TextStyle(color: colors.onPrimaryContainer)),
            childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            children: [
              DefaultTextStyle(
                  style: Theme.of(context)
                      .textTheme
                      .bodyMedium!
                      .copyWith(color: colors.onPrimaryContainer),
                  child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (s != null) ...[
                          Wrap(spacing: 16, runSpacing: 4, children: [
                            for (final value in [
                              tr(
                                  pl: 'Gra ${s.guesses}',
                                  en: 'Game ${s.guesses}'),
                              tr(
                                  pl: 'Wpisy ${s.posts}',
                                  en: 'Posts ${s.posts}'),
                              tr(
                                  pl: 'Pomoc ${s.answers}',
                                  en: 'Help ${s.answers}')
                            ])
                              Text(value,
                                  style: const TextStyle(
                                      fontWeight: FontWeight.bold))
                          ]),
                          const SizedBox(height: 10)
                        ],
                        Text(tr(
                            pl: 'Jedna próba na zdjęcie. Liczy się różnica względem wartości podanej przez autora.',
                            en: 'One guess per photo. The difference is measured against the author’s value.')),
                        const SizedBox(height: 8),
                        for (final item in [
                          (tr(pl: 'Dokładny wynik', en: 'Exact match'), 20),
                          (tr(pl: 'Pomyłka do 5%', en: 'Within 5%'), 10),
                          (
                            tr(
                                pl: 'Powyżej 5% do 10%',
                                en: 'Over 5% through 10%'),
                            5
                          ),
                          (tr(pl: 'Powyżej 10%', en: 'Over 10%'), 0)
                        ])
                          Padding(
                              padding: const EdgeInsets.symmetric(vertical: 3),
                              child: Row(children: [
                                Expanded(child: Text(item.$1)),
                                Text('+${item.$2}',
                                    style: const TextStyle(
                                        fontWeight: FontWeight.bold))
                              ])),
                        const SizedBox(height: 8),
                        Text(tr(
                            pl: '+3 za wpis polubiony przez co najmniej jedną inną osobę. +10 za odpowiedź wybraną przez autora pytania.',
                            en: '+3 for a post liked by at least one other person. +10 for an answer selected by the person who asked.')),
                        const SizedBox(height: 8),
                        Text(tr(
                            pl: 'Liczą się widoczne wpisy i aktualne reakcje. Cofnięcie wyboru lub usunięcie wpisu zmienia wynik.',
                            en: 'Only visible posts and current reactions count. Reversals or deletions change the score.'))
                      ]))
            ]));
  }

  @override
  Widget build(BuildContext context) {
    if (!current) return expired();
    final tr = context.tr;
    return Scaffold(
        appBar:
            AppBar(title: Text(tr(pl: 'Ile amperów?', en: 'Guess the amps'))),
        body: WorkspaceBody(
            maxWidth: 620,
            child: RefreshIndicator(
                onRefresh: _load,
                child: ListView(
                    physics: const AlwaysScrollableScrollPhysics(),
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 36),
                    children: [
                      _points(),
                      const SizedBox(height: 12),
                      Wrap(spacing: 8, runSpacing: 4, children: [
                        FilledButton.icon(
                            onPressed: _add,
                            icon: const Icon(Icons.add_a_photo_outlined,
                                size: 20),
                            label: Text(
                                tr(pl: 'Dodaj zagadkę', en: 'Add challenge'))),
                        if (selected != null)
                          TextButton(
                              onPressed: () {
                                selected = null;
                                _load();
                              },
                              child: Text(tr(
                                  pl: 'Wszystkie zagadki',
                                  en: 'All challenges')))
                      ]),
                      if (selected == null)
                        Wrap(spacing: 8, children: [
                          for (final v in {
                            'pending': tr(pl: 'Zgaduj', en: 'Play'),
                            'played': tr(pl: 'Wyniki', en: 'Results'),
                            'mine': tr(pl: 'Moje', en: 'My posts')
                          }.entries)
                            ChoiceChip(
                                key: Key('weld-${v.key}'),
                                label: Text(v.value),
                                selected: view == v.key,
                                showCheckmark: false,
                                onSelected: (_) {
                                  if (view != v.key) {
                                    view = v.key;
                                    _load();
                                  }
                                })
                        ]),
                      const SizedBox(height: 8),
                      for (final round in rounds)
                        _RoundCard(
                            key: ValueKey(round.post.id),
                            round: round,
                            action: _action,
                            scored: (item, points) {
                              if (!current) return;
                              final i = rounds.indexOf(round);
                              if (i < 0) return;
                              setState(() {
                                rounds[i] = item;
                                score = points;
                              });
                            }),
                      if (loading)
                        const LinearProgressIndicator()
                      else if (failed || missing) ...[
                        Text(missing
                            ? tr(
                                pl: 'Zagadka jest niedostępna.',
                                en: 'Challenge unavailable.')
                            : tr(
                                pl: 'Nie udało się wczytać gry. Sprawdź połączenie.',
                                en: 'Could not load the game. Check your connection.')),
                        TextButton(
                            onPressed: () => _load(older: next != null),
                            child:
                                Text(tr(pl: 'Spróbuj ponownie', en: 'Retry')))
                      ] else ...[
                        if (rounds.isEmpty)
                          Padding(
                              padding: const EdgeInsets.symmetric(vertical: 24),
                              child: Column(children: [
                                Icon(Icons.bolt_rounded,
                                    size: 46,
                                    color:
                                        Theme.of(context).colorScheme.primary),
                                const SizedBox(height: 10),
                                Text(
                                    switch (view) {
                                      'played' => tr(
                                          pl: 'Tutaj zobaczysz swoje odpowiedzi i zdobyte punkty.',
                                          en: 'Your guesses and earned points will appear here.'),
                                      'mine' => tr(
                                          pl: 'Dodaj zdjęcie spoiny i sprawdź, ile osób podejmie wyzwanie.',
                                          en: 'Share a weld photo and see how many people try it.'),
                                      _ => next == null
                                          ? tr(
                                              pl:
                                                  'Na razie nie ma nowych spoin. Dodaj własną zagadkę lub zajrzyj do wyników.',
                                              en:
                                                  'No new welds right now. Add your own or check your results.')
                                          : tr(
                                              pl: 'Brak widocznych zagadek na tej stronie.',
                                              en: 'No visible challenges on this page.')
                                    },
                                    textAlign: TextAlign.center)
                              ])),
                        if (next != null)
                          OutlinedButton(
                              onPressed: () => _load(older: true),
                              child: Text(
                                  tr(pl: 'Pokaż starsze', en: 'Load older')))
                      ]
                    ]))));
  }
}

// Never turn a pasted signed or fractional value into a different guess.
int _ampValue(String raw) {
  final text = raw.trim();
  if (!RegExp(r'^[0-9]{1,4}$').hasMatch(text)) return 0;
  return int.parse(text);
}

class _AmpField extends StatelessWidget {
  const _AmpField(this.controller,
      {required this.enabled, required this.label, this.change});
  final TextEditingController controller;
  final bool enabled;
  final String label;
  final ValueChanged<String>? change;
  @override
  Widget build(BuildContext context) => TextField(
      key: const Key('weld-amps'),
      controller: controller,
      enabled: enabled,
      onChanged: change,
      keyboardType: numberKeyboard(decimal: false),
      inputFormatters: numberInputFormatters(decimal: false),
      decoration: InputDecoration(
          labelText: label, suffixText: 'A', hintText: '1–2000'));
}

class _RoundCard extends StatefulWidget {
  const _RoundCard(
      {super.key,
      required this.round,
      required this.scored,
      required this.action});
  final WeldRound round;
  final void Function(WeldRound, CommunityScore) scored;
  final void Function(ChatMessage, String) action;
  @override
  State<_RoundCard> createState() => _RoundState();
}

class _RoundState extends State<_RoundCard> with _GameSession {
  final input = TextEditingController();
  bool busy = false;
  String? error;
  @override
  void dispose() {
    input.dispose();
    super.dispose();
  }

  bool photoReady = false;
  int reload = 0;
  Future<void> _guess() async {
    if (!current || !photoReady || busy || widget.round.answer != null) return;
    final value = _ampValue(input.text);
    final tr = context.tr;
    if (value < 1 || value > 2000) {
      setState(() => error = tr(
          pl: 'Wpisz całkowitą liczbę od 1 do 2000 A.',
          en: 'Enter a whole number from 1 to 2000 A.'));
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final result =
          await ChatService.instance.guessAmps(widget.round.post.id, value);
      if (!current) return;
      widget.scored(result.item, result.score);
    } catch (e) {
      if (current) {
        setState(() => error = e is ApiException && e.statusCode == 404
            ? tr(
                pl: 'Zagadka jest już niedostępna.',
                en: 'This round is no longer available.')
            : tr(
                pl: 'Nie udało się potwierdzić wyniku. Ponów próbę. Liczy się pierwsza zapisana odpowiedź.',
                en: 'Could not confirm your result. Try again. Only the first saved guess counts.'));
      }
    } finally {
      if (current) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final r = widget.round, m = r.post;
    final tr = context.tr,
        theme = Theme.of(context),
        colors = theme.colorScheme;
    final mine = m.mine == true, guess = r.guess;
    final delta = guess == null ? 0 : (r.answer! - guess).abs();
    return Card(
        margin: const EdgeInsets.only(bottom: 16),
        child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(children: [
                    Expanded(
                        child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                          Text(
                              [if (r.process != 'OTHER') r.process, m.nickname]
                                  .join(' · '),
                              style: theme.textTheme.titleMedium,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis),
                          Text(
                              tr(
                                  pl: 'Liczba prób · ${r.attempts}',
                                  en: 'Guesses · ${r.attempts}'),
                              style: theme.textTheme.bodySmall)
                        ])),
                    PopupMenuButton<String>(
                        enabled: !busy,
                        onSelected: (v) => widget.action(m, v),
                        itemBuilder: (_) => [
                              if (mine)
                                PopupMenuItem(
                                    value: 'delete',
                                    child: Text(tr(
                                        pl: 'Usuń zagadkę',
                                        en: 'Delete challenge')))
                              else ...[
                                PopupMenuItem(
                                    value: 'report',
                                    child: Text(tr(pl: 'Zgłoś', en: 'Report'))),
                                PopupMenuItem(
                                    value: 'block',
                                    child: Text(tr(
                                        pl: 'Zablokuj autora',
                                        en: 'Block author')))
                              ]
                            ])
                  ]),
                  _BoardPhoto(m.id,
                      key: ValueKey(reload),
                      full: true,
                      onReady: photoReady
                          ? null
                          : () {
                              if (current && !photoReady) {
                                setState(() => photoReady = true);
                              }
                            }, retry: () {
                    if (current) {
                      setState(() {
                        reload++;
                        photoReady = false;
                      });
                    }
                  }),
                  if (mine)
                    Text(
                        tr(
                            pl: 'Twoja zagadka · ${r.answer} A',
                            en: 'Your challenge · ${r.answer} A'),
                        style: theme.textTheme.titleMedium)
                  else if (guess == null) ...[
                    Text(
                        tr(
                            pl: 'Jakim prądem wykonano tę spoinę?',
                            en: 'What current was used for this weld?'),
                        style: theme.textTheme.titleMedium),
                    const SizedBox(height: 14),
                    _AmpField(input, enabled: !busy && photoReady, change: (_) {
                      if (error != null) setState(() => error = null);
                    }, label: tr(pl: 'Twój typ', en: 'Your guess')),
                    const SizedBox(height: 10),
                    FilledButton.icon(
                        key: Key('guess-${m.id}'),
                        onPressed: busy || !photoReady ? null : _guess,
                        icon: const Icon(Icons.bolt_rounded),
                        label: Text(busy
                            ? tr(pl: 'Sprawdzam…', en: 'Checking…')
                            : tr(pl: 'Zgaduję', en: 'Submit guess'))),
                    if (error != null)
                      Text(error!, style: TextStyle(color: colors.error)),
                    const SizedBox(height: 4),
                    Text(
                        tr(
                            pl: 'Masz jedną próbę. Do zdobycia 20 pkt.',
                            en: 'One guess. Earn up to 20 points.'),
                        textAlign: TextAlign.center,
                        style: theme.textTheme.bodySmall)
                  ] else
                    Container(
                        key: Key('result-${m.id}'),
                        decoration: BoxDecoration(
                            color: colors.secondaryContainer,
                            borderRadius: BorderRadius.circular(14)),
                        padding: const EdgeInsets.all(14),
                        child: Semantics(
                            liveRegion: true,
                            child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                      [
                                        delta == 0
                                            ? tr(pl: 'W punkt!', en: 'Spot on!')
                                            : tr(
                                                pl: 'Różnica $delta A',
                                                en: 'Off by $delta A'),
                                        tr(
                                            pl: '+${r.points} pkt',
                                            en: '+${r.points} pts')
                                      ].join('  ·  '),
                                      style: theme.textTheme.titleMedium
                                          ?.copyWith(
                                              color:
                                                  colors.onSecondaryContainer,
                                              fontWeight: FontWeight.bold)),
                                  const SizedBox(height: 6),
                                  Text(
                                      tr(
                                          pl: 'Twój typ · $guess A',
                                          en: 'Your guess · $guess A'),
                                      style: TextStyle(
                                          color: colors.onSecondaryContainer)),
                                  Text(
                                      tr(
                                          pl: 'Autor podał · ${r.answer} A',
                                          en: 'Author’s value · ${r.answer} A'),
                                      style: TextStyle(
                                          color: colors.onSecondaryContainer,
                                          fontWeight: FontWeight.w700)),
                                  const SizedBox(height: 8),
                                  Text(
                                    switch (r.points) {
                                      20 => tr(pl: 'Dokładne trafienie', en: 'Exact match'),
                                      10 => tr(pl: 'Różnica do 5% włącznie', en: 'Within 5%'),
                                      5 => tr(pl: 'Różnica powyżej 5% do 10%', en: 'More than 5% and up to 10% off'),
                                      _ => tr(pl: 'Różnica powyżej 10%', en: 'More than 10% off'),
                                    },
                                    style: theme.textTheme.bodyMedium?.copyWith(color: colors.onSecondaryContainer),
                                  ),
                                ]))),
                  const SizedBox(height: 8),
                  Text(
                      tr(
                          pl: 'To zabawa. Zdjęcie nie wystarcza do ustalenia parametrów spawania.',
                          en: 'Just for fun. A photo alone cannot determine welding settings.'),
                      style: theme.textTheme.bodySmall)
                ])));
  }
}

class WeldComposer extends StatefulWidget {
  const WeldComposer(
      {super.key,
      this.recoveredPhoto,
      this.choosePhoto = pickWeldPhoto,
      this.capturePhoto = takeWeldPhoto});
  final Uint8List? recoveredPhoto;
  final Future<Uint8List?> Function() choosePhoto, capturePhoto;
  @override
  State<WeldComposer> createState() => _WeldComposerState();
}

class _WeldComposerState extends State<WeldComposer> with _GameSession {
  final input = TextEditingController();
  late Uint8List? photo = widget.recoveredPhoto;
  String? process, error;
  bool busy = false;
  final _scroll = ScrollController();

  // Local to this composer and session. A lost acknowledgement must be
  // recoverable even after the author changes a field and then undoes it.
  final _keys = <(String, String, int), String>{};
  final _unconfirmed = <String>{};
  String? _photoHash;

  bool get _retrying {
    final hash = _photoHash;
    final method = process;
    if (hash == null || method == null) return false;
    final key = _keys[(hash, method, _ampValue(input.text))];
    return key != null && _unconfirmed.contains(key);
  }

  void _showError(String message) {
    setState(() => error = message);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!current || error == null || !_scroll.hasClients) return;
      unawaited(_scroll.animateTo(_scroll.position.maxScrollExtent,
          duration: const Duration(milliseconds: 180), curve: Curves.easeOut));
    });
  }

  @override
  void dispose() {
    _scroll.dispose();
    input.dispose();
    super.dispose();
  }

  Future<void> _pick(bool camera) async {
    if (!current || busy) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final bytes =
          await (camera ? widget.capturePhoto() : widget.choosePhoto());
      if (bytes != null && current) {
        setState(() {
          photo = bytes;
          _photoHash = _keys.isEmpty ? null : sha256.convert(bytes).toString();
        });
      }
    } catch (_) {
      if (mounted && current) {
        setState(() => error = context.tr(
            pl: 'Nie udało się otworzyć zdjęcia. Spróbuj ponownie.',
            en: 'Could not open photo. Try again.'));
      }
    } finally {
      if (current) setState(() => busy = false);
    }
  }

  Future<void> _send() async {
    if (!current || busy) return;
    FocusScope.of(context).unfocus();
    final tr = context.tr;
    final amps = _ampValue(input.text);
    final method = process;
    final image = photo;
    if (image == null || method == null || amps < 1 || amps > 2000) {
      _showError(image == null
          ? tr(pl: 'Dodaj zdjęcie spoiny.', en: 'Add a weld photo.')
          : method == null
              ? tr(
                  pl: 'Wybierz metodę spawania.',
                  en: 'Choose a welding process.')
              : tr(
                  pl: 'Wpisz całkowitą liczbę od 1 do 2000 A.',
                  en: 'Enter a whole number from 1 to 2000 A.'));
      return;
    }
    setState(() {
      busy = true;
      error = null;
    });
    String? requestKey;
    try {
      if (!await ensureCommunityAccess(context) || !current) return;
      final hash = _photoHash ??= sha256.convert(image).toString();
      requestKey = _keys
          .putIfAbsent((hash, method, amps), ChatService.newIdempotencyKey);
      final m = await ChatService.instance.postMessage(
          room: 'board',
          text: '',
          photo: image,
          weld: (amps: amps, process: method),
          idempotencyKey: requestKey);
      if (!m.isWeld || !m.hasPhoto || m.mine != true) {
        throw const FormatException('Publication not confirmed');
      }
      if (mounted && current) Navigator.pop(context, true);
    } catch (e) {
      if (!current) return;
      final status = e is ApiException ? e.statusCode : null;
      if (requestKey != null &&
          (status == null || status >= 500 || status == 408)) {
        _unconfirmed.add(requestKey);
      }
      _showError(switch (status) {
        409 => tr(
            pl: 'Nie udało się dodać zdjęcia. Sprawdź swoje zagadki w zakładce „Moje” lub wybierz inne zdjęcie.',
            en: 'Could not add this photo. Check “My posts” for your challenge or choose a different photo.'),
        429 => tr(
            pl: 'Limit publikacji. Spróbuj później. Możesz dodać do 5 zagadek na dobę.',
            en: 'Posting limit reached. Try later. Up to 5 challenges per day.'),
        404 => tr(
            pl: 'Gra jest chwilowo niedostępna. Zdjęcie nie trafiło do zwykłych wpisów.',
            en: 'Game unavailable. Your photo was not sent as a regular post.'),
        _ => tr(
            pl: 'Nie potwierdzono publikacji. Ponów bez zmiany danych lub sprawdź zakładkę „Moje”.',
            en: 'Publication not confirmed. Retry with the same details or check “My posts”.')
      });
    } finally {
      if (current) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!current) return expired();
    final tr = context.tr,
        theme = Theme.of(context),
        colors = theme.colorScheme;
    final data = photo;
    return Scaffold(
        appBar:
            AppBar(title: Text(tr(pl: 'Dodaj zagadkę', en: 'Add challenge'))),
        body: WorkspaceBody(
            maxWidth: 580,
            child: ListView(
                controller: _scroll,
                padding: const EdgeInsets.fromLTRB(16, 10, 16, 36),
                children: [
                  Text(tr(pl: 'Pokaż swoją spoinę', en: 'Show your weld'),
                      style: theme.textTheme.titleLarge),
                  const SizedBox(height: 6),
                  Text(tr(
                      pl: 'Wybierz zbliżenie bez danych firmy, twarzy i widocznych nastaw urządzenia.',
                      en: 'Use a close-up without company details, faces or visible machine settings.')),
                  const SizedBox(height: 12),
                  if (data != null)
                    Semantics(
                        button: true,
                        label: tr(pl: 'Powiększ zdjęcie', en: 'Enlarge photo'),
                        child: InkWell(
                            key: const Key('weld-preview'),
                            onTap: busy
                                ? null
                                : () {
                                    if (current) {
                                      _inspectBoardPhoto(
                                          context,
                                          Image.memory(data,
                                              fit: BoxFit.contain,
                                              semanticLabel: tr(
                                                  pl: 'Podgląd spoiny',
                                                  en: 'Weld preview')));
                                    }
                                  },
                            child: SizedBox(
                                height: 212,
                                child: Center(
                                    child: ClipRRect(
                                        borderRadius: BorderRadius.circular(16),
                                        child: Image.memory(data,
                                            fit: BoxFit.contain,
                                            semanticLabel: tr(
                                                pl: 'Podgląd spoiny',
                                                en: 'Weld preview'),
                                            frameBuilder:
                                                (context, child, frame, _) {
                                          if (frame == null) {
                                            return const SizedBox.square(
                                                dimension: 28,
                                                child:
                                                    CircularProgressIndicator(
                                                        strokeWidth: 3));
                                          }
                                          return Stack(
                                              alignment: Alignment.center,
                                              children: [
                                                child,
                                                const Positioned(
                                                    right: 8,
                                                    bottom: 8,
                                                    child: CircleAvatar(
                                                        radius: 18,
                                                        backgroundColor:
                                                            Colors.black87,
                                                        child: Icon(
                                                            Icons.zoom_in,
                                                            color:
                                                                Colors.white)))
                                              ]);
                                        })))))),
                  if (data != null) const SizedBox(height: 10),
                  Wrap(spacing: 8, runSpacing: 6, children: [
                    OutlinedButton.icon(
                        key: const Key('weld-pick'),
                        onPressed: busy ? null : () => _pick(false),
                        icon: const Icon(Icons.photo_library_outlined),
                        label: Text(data == null
                            ? tr(pl: 'Galeria', en: 'Gallery')
                            : tr(pl: 'Zmień zdjęcie', en: 'Change photo'))),
                    if (canTakeBoardPhoto)
                      OutlinedButton.icon(
                          onPressed: busy ? null : () => _pick(true),
                          icon: const Icon(Icons.camera_alt_outlined),
                          label: Text(tr(pl: 'Aparat', en: 'Camera')))
                  ]),
                  const SizedBox(height: 14),
                  Text(tr(pl: 'Metoda spawania', en: 'Welding process'),
                      style: theme.textTheme.titleMedium),
                  Wrap(spacing: 8, children: [
                    for (final m in [
                      'TIG',
                      'MIG',
                      'MAG',
                      'MMA',
                      'FCAW',
                      'SAW',
                      'OTHER'
                    ])
                      ChoiceChip(
                          key: Key('process-$m'),
                          label: Text(
                              m == 'OTHER' ? tr(pl: 'Inna', en: 'Other') : m),
                          selected: process == m,
                          onSelected: busy
                              ? null
                              : (_) => setState(() {
                                    if (process != m) error = null;
                                    process = m;
                                  }))
                  ]),
                  const SizedBox(height: 16),
                  _AmpField(input,
                      enabled: !busy,
                      label: tr(pl: 'Prąd spawania', en: 'Welding current'),
                      change: (_) => setState(() => error = null)),
                  const SizedBox(height: 10),
                  Text(tr(
                      pl: 'Zdjęcie i metoda pojawią się publicznie na tablicy. Gracz pozna wartość w amperach dopiero po odpowiedzi.',
                      en: 'Your photo and process will be public on the board. Players see the amperage only after guessing.')),
                  const SizedBox(height: 14),
                  if (error != null)
                    Padding(
                        padding: const EdgeInsets.only(bottom: 10),
                        child: Semantics(
                            liveRegion: true,
                            child: Text(error!,
                                style: TextStyle(color: colors.error)))),
                  FilledButton.icon(
                      key: const Key('weld-publish'),
                      onPressed: busy ? null : _send,
                      icon:
                          Icon(_retrying ? Icons.refresh : Icons.bolt_rounded),
                      label: Text(_retrying
                          ? tr(pl: 'Ponów publikację', en: 'Retry publication')
                          : tr(
                              pl: 'Opublikuj zagadkę',
                              en: 'Publish challenge'))),
                  if (busy) const LinearProgressIndicator(),
                ])));
  }
}
