import 'dart:async';
import 'package:flutter/material.dart';
import '../../i18n/app_language.dart';
import '../../screens/account_screen.dart';
import '../../services/account_service.dart';
import '../../widgets/workshop_app_bar.dart';
import '../../widgets/tool_registry.dart' show toolById, ToolSection;
import '../../widgets/local_record_scope.dart';
import '../../widgets/account_session_popup.dart';
import 'idea_service.dart';

String _label(BuildContext c, String key) {
  String tr(String pl, String en) => c.tr(pl: pl, en: en);
  return switch (key) {
    'top' => tr('Popularne', 'Popular'),
    'new' => tr('Najnowsze', 'Newest'),
    'mine' => tr('Moje', 'Mine'),
    'supported' => tr('Poparte', 'Supported'),
    'pending' => tr('Do oceny', 'In review'),
    'open' => tr('Głosowanie', 'Open for votes'),
    'planned' => tr('W planie', 'Planned'),
    'working' => tr('W realizacji', 'In development'),
    'done' => tr('Wdrożone', 'Released'),
    'declined' => tr('Nieprzyjęte', 'Declined'),
    'general' => tr('Cała aplikacja', 'General'),
    'pid' => 'P&ID',
    'iso' => tr('Izometria', 'Isometrics'),
    'fitting' => tr('Montaż', 'Pipe fitting'),
    'welding' => tr('Spawanie', 'Welding'),
    'community' => tr('Społeczność', 'Community'),
    'tool' => tr('Nowe narzędzie', 'New tool'),
    'improvement' => tr('Ulepszenie', 'Improvement'),
    _ => key
  };
}

class IdeaBoard extends StatelessWidget {
  const IdeaBoard(
      {super.key,
      this.moduleId,
      this.reviewQueue = false,
      this.hasPrivateDraft = false});
  final bool reviewQueue;
  final String? moduleId;
  final bool hasPrivateDraft;
  @override
  Widget build(BuildContext context) => LocalRecordScope(
      builder: (_, session) =>
          _Board(session, moduleId, reviewQueue, hasPrivateDraft));
}

class _Board extends StatefulWidget {
  const _Board(
      this.session, this.moduleId, this.reviewQueue, this.hasPrivateDraft);
  final bool hasPrivateDraft;
  final bool reviewQueue;
  final LocalRecordSession session;
  final String? moduleId;
  @override
  State<_Board> createState() => _BoardState();
}

class _BoardState extends State<_Board> {
  late final api = IdeaService(widget.session);
  final search = TextEditingController();
  final scroll = ScrollController();
  Timer? debounce;
  String view = 'top';
  int generation = 0, offset = 0, pending = 0;
  bool loading = true, more = false, busy = false;
  String? error, notice;
  IdeaDraft? draft;
  List<Idea> entries = [];
  bool get active => mounted && widget.session.isCurrent;
  bool get signed => api.account.account != null;
  String tr(String pl, String en) => context.tr(pl: pl, en: en);
  @override
  void initState() {
    super.initState();
    if (widget.reviewQueue && api.account.isAdmin) view = 'pending';
    load();
  }

  @override
  void dispose() {
    debounce?.cancel();
    search.dispose();
    scroll.dispose();
    super.dispose();
  }

  String explain(Object e) => switch (e is AccountException ? e.status : null) {
        401 => tr('Zaloguj się ponownie.', 'Sign in again.'),
        403 => tr('Brak uprawnień.', 'Permission denied.'),
        404 => tr(
            'Tablica lub pomysł są niedostępne. Prywatne zgłoszenia nadal działają osobno.',
            'The board or idea is unavailable. Private feedback is separate.'),
        409 => tr('Dane się zmieniły. Odśwież listę.',
            'Something changed. Refresh the list.'),
        429 =>
          tr('Osiągnięto limit. Spróbuj później.', 'Limit reached. Try later.'),
        400 => tr('Sprawdź dane formularza.', 'Check your entries.'),
        _ => tr('Nie udało się potwierdzić operacji. Sprawdź połączenie.',
            'Could not confirm the action. Check your connection.'),
      };
  Future<void> load({bool append = false}) async {
    debounce?.cancel();
    final g = ++generation;
    setState(() {
      loading = true;
      error = null;
    });
    try {
      await api.account.load();
      if (!active || g != generation) return;
      final saved = signed || api.account.localOwnerId != null
          ? await api.waiting()
          : null;
      if (!active || g != generation) return;
      setState(() => draft = saved);
      final page =
          await api.list(view, search.text, offset: append ? offset : 0);
      if (!active || g != generation) return;
      setState(() {
        entries = {
          if (append)
            for (final x in entries) x.id: x,
          for (final x in page.items) x.id: x
        }.values.toList();
        offset = (append ? offset : 0) + page.items.length;
        more = page.more;
        pending = page.pending;
      });
    } catch (e) {
      if (active && g == generation) setState(() => error = explain(e));
    } finally {
      if (active && g == generation) setState(() => loading = false);
    }
  }

  void reset(String next, {bool keepSearch = false}) {
    if (!active) return;
    debounce?.cancel();
    generation++;
    setState(() {
      view = next;
      if (!keepSearch) search.clear();
      entries = [];
      more = false;
      notice = null;
      error = null;
      loading = true;
    });
    if (scroll.hasClients) scroll.jumpTo(0);
    if (keepSearch) {
      debounce = Timer(const Duration(milliseconds: 330), load);
    } else {
      load();
    }
  }

  Future<void> signIn() async {
    final nav = Navigator.of(context);
    if (widget.hasPrivateDraft) {
      final login = await showOwnerBoundDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
                scrollable: true,
                title:
                    Text(tr('Masz prywatny szkic', 'You have a private draft')),
                content: Text(tr(
                    'Po zalogowaniu niezapisana treść i zdjęcie znikną z formularza. Możesz najpierw wysłać zgłoszenie bez logowania.',
                    'Signing in clears the unsaved message and photo from the form. You can send your private report first without signing in.')),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(ctx, true),
                      child: Text(
                          tr('Przejdź do logowania', 'Continue to sign in'))),
                  FilledButton(
                      onPressed: () => Navigator.pop(ctx, false),
                      child: Text(tr('Wróć do szkicu', 'Back to draft'))),
                ],
              ));
      if (!active || login == null) return;
      if (!login) {
        nav.pop();
        return;
      }
    }
    await nav.push(MaterialPageRoute(
        builder: (_) => AccountScreen(onAuthenticated: () => nav.pop())));
    if (active) await load();
  }

  Future<void> act(Future<void> Function() task) async {
    if (!active || busy) return;
    debounce?.cancel();
    generation++;
    setState(() {
      busy = true;
      loading = false;
      notice = null;
      error = null;
    });
    try {
      await task();
    } catch (e) {
      if (!active) return;
      final message = explain(e);
      await load();
      if (active) {
        setState(() => error = message);
        if (scroll.hasClients) scroll.jumpTo(0);
      }
    } finally {
      if (active) setState(() => busy = false);
    }
  }

  Future<void> send(IdeaDraft data) => act(() async {
        final result = await api.submit(data);
        if (!active) return;
        reset('mine');
        setState(() {
          draft = null;
          notice = result.status == 'pending'
              ? tr(
                  'Pomysł czeka na ocenę. Na razie widzisz go tylko Ty i administrator.',
                  'Your idea is awaiting review. Only you and the administrator can see it.')
              : tr('Pomysł jest już zapisany.', 'Idea already submitted.');
        });
      });
  Future<void> compose() async {
    if (!signed) {
      await signIn();
      return;
    }
    if (draft != null) {
      if (scroll.hasClients) scroll.jumpTo(0);
      return;
    }
    final id = widget.moduleId ?? '';
    final area = switch (id) {
      'pid_model' => 'pid',
      'iso_notebook' || 'iso_scanner' => 'iso',
      _ => switch (toolById(id)?.section) {
          ToolSection.fitter => 'fitting',
          ToolSection.welder => 'welding',
          null => 'general',
        }
    };
    final data = await Navigator.push<IdeaDraft>(
        context, ownerBoundPageRoute(builder: (_) => _Compose(area)));
    if (active && data != null) await send(data);
  }

  Future<bool> confirm(String title, String message, String action) async =>
      await showOwnerBoundDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
                  scrollable: true,
                  title: Text(title),
                  content: Text(message),
                  actions: [
                    TextButton(
                        onPressed: () => Navigator.pop(ctx),
                        child: Text(tr('Anuluj', 'Cancel'))),
                    FilledButton(
                        onPressed: () => Navigator.pop(ctx, true),
                        child: Text(action))
                  ])) ==
      true;
  Future<void> moderate(Idea item) async {
    final result = await Navigator.push<(String, String)>(
        context, ownerBoundPageRoute(builder: (_) => _Decision(item)));
    if (!active || result == null) return;
    await act(() async {
      await api.decide(item, result.$1, result.$2);
      if (active) await load();
    });
  }

  Widget card(Idea x) {
    final colors = Theme.of(context).colorScheme;
    final style = Theme.of(context).textTheme;
    final visible = ['open', 'planned', 'working', 'done'].contains(x.status);
    return Card(
        margin: const EdgeInsets.only(bottom: 12),
        child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        DecoratedBox(
                            decoration: BoxDecoration(
                                color: colors.secondaryContainer,
                                borderRadius: BorderRadius.circular(8)),
                            child: Padding(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 10, vertical: 5),
                                child: Text(_label(context, x.status),
                                    style: style.labelLarge?.copyWith(
                                        color: colors.onSecondaryContainer)))),
                        Text(_label(context, x.area), style: style.labelLarge),
                        if (x.kind == 'tool')
                          Text(_label(context, x.kind),
                              style: style.labelLarge),
                      ]),
                  const SizedBox(height: 12),
                  Text(x.title, style: style.titleMedium),
                  const SizedBox(height: 6),
                  Text(x.description, style: style.bodyLarge),
                  if (x.response.isNotEmpty) ...[
                    const Divider(height: 24),
                    Text(tr('Od zespołu', 'Team update'),
                        style:
                            style.labelLarge?.copyWith(color: colors.primary)),
                    Text(x.response)
                  ],
                  const SizedBox(height: 10),
                  Wrap(
                      spacing: 8,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        if (visible && (x.status != 'done' || x.supported))
                          OutlinedButton.icon(
                              key: ValueKey('vote-${x.id}'),
                              onPressed: busy || loading
                                  ? null
                                  : () => !signed
                                      ? signIn()
                                      : act(() async {
                                          final updated =
                                              await api.vote(x, !x.supported);
                                          if (active) {
                                            setState(() {
                                              if (view == 'supported' &&
                                                  !updated.supported) {
                                                entries.removeWhere(
                                                    (i) => i.id == x.id);
                                                offset--;
                                              } else {
                                                entries = [
                                                  for (final entry in entries)
                                                    entry.id == x.id
                                                        ? updated
                                                        : entry
                                                ];
                                              }
                                            });
                                          }
                                        }),
                              icon: Icon(
                                  x.supported
                                      ? Icons.check_circle
                                      : Icons.thumb_up_outlined,
                                  size: 19),
                              label: Text(
                                  '${x.supported ? tr("Cofnij głos", "Undo vote") : tr("Popieram", "Support")} · ${x.votes}'))
                        else if (visible)
                          Text(tr('Głosy: ${x.votes}', 'Votes: ${x.votes}')),
                        if (api.account.isAdmin && x.status != 'declined')
                          TextButton(
                              onPressed: busy ? null : () => moderate(x),
                              child: Text(x.status == 'pending'
                                  ? tr('Oceń', 'Review')
                                  : tr('Zmień status', 'Update status'))),
                        if (x.own)
                          TextButton(
                              onPressed: busy
                                  ? null
                                  : () async {
                                      if (!await confirm(
                                          tr('Wycofać pomysł?',
                                              'Withdraw idea?'),
                                          tr('Treść pomysłu i głosy zostaną usunięte.',
                                              'This removes the idea and its votes.'),
                                          tr('Wycofaj', 'Withdraw'))) {
                                        return;
                                      }
                                      await act(() async {
                                        await api.withdraw(x);
                                        if (active) await load();
                                      });
                                    },
                              child: Text(tr('Wycofaj', 'Withdraw'))),
                      ])
                ])));
  }

  Widget retry(IdeaDraft data) => Card(
      color: Theme.of(context).colorScheme.surfaceContainerHigh,
      child: Padding(
          padding: const EdgeInsets.all(14),
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Text(tr('Sprawdź wysyłkę', 'Check submission'),
                style: Theme.of(context).textTheme.titleMedium),
            Text(data.title),
            Text(data.description),
            Text(tr(
                'Brak potwierdzenia. Kopia jest na tym urządzeniu. Ponowienie nie doda drugiego pomysłu.',
                'Delivery unconfirmed. Saved on this device. Retrying will not create a duplicate.')),
            Wrap(children: [
              FilledButton(
                  onPressed: busy ? null : () => send(data),
                  child: Text(tr('Ponów wysyłkę', 'Retry submission'))),
              TextButton(
                  onPressed: busy
                      ? null
                      : () async {
                          if (!await confirm(
                              tr('Usunąć lokalną kopię?', 'Remove local copy?'),
                              tr('Sprawdź w „Moje”, czy pomysł dotarł.',
                                  'Check Mine to see if the idea arrived.'),
                              tr('Usuń', 'Remove'))) {
                            return;
                          }
                          await act(() async {
                            await api.discard(data);
                            if (active) await load();
                          });
                        },
                  child: Text(tr('Usuń kopię', 'Remove copy')))
            ])
          ])));
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
        appBar: workshopAppBar(context,
            title: Text(tr('Pomysły społeczności', 'Community ideas')),
            actions: [
              IconButton(
                  onPressed: busy || loading ? null : () => load(),
                  tooltip: tr('Odśwież', 'Refresh'),
                  icon: const Icon(Icons.refresh))
            ]),
        body: SafeArea(
            child: Align(
                alignment: Alignment.topCenter,
                child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 720),
                    child: RefreshIndicator(
                        onRefresh: () async {
                          if (!busy) await load();
                        },
                        child: ListView(
                            controller: scroll,
                            physics: const AlwaysScrollableScrollPhysics(),
                            padding: const EdgeInsets.all(16),
                            keyboardDismissBehavior:
                                ScrollViewKeyboardDismissBehavior.onDrag,
                            children: [
                              if (view == 'pending')
                                Text(
                                    tr('Sprawdź treść przed publikacją.',
                                        'Review the text before publication.'),
                                    style: theme.textTheme.titleMedium)
                              else if (draft case final saved?)
                                retry(saved)
                              else ...[
                                Text(
                                    tr('Sprawdź, czy ktoś już zgłosił podobny pomysł. Poprzyj go lub zaproponuj własny.',
                                        'Look for a similar idea. Support it or suggest your own.'),
                                    style: theme.textTheme.bodyLarge),
                                const SizedBox(height: 12),
                                FilledButton.icon(
                                    key: const Key('idea-add'),
                                    onPressed: busy ? null : compose,
                                    icon: const Icon(Icons.add),
                                    label: Text(signed
                                        ? tr('Zaproponuj zmianę',
                                            'Suggest a change')
                                        : tr('Zaloguj się, aby dodać pomysł',
                                            'Sign in to suggest an idea'))),
                              ],
                              const SizedBox(height: 14),
                              TextField(
                                  controller: search,
                                  enabled: !busy,
                                  maxLength: 90,
                                  onChanged: (_) =>
                                      reset(view, keepSearch: true),
                                  textInputAction: TextInputAction.search,
                                  onSubmitted: (_) => load(),
                                  decoration: InputDecoration(
                                      counterText: '',
                                      hintText:
                                          tr('Szukaj pomysłu', 'Search ideas'),
                                      prefixIcon: const Icon(Icons.search),
                                      suffixIcon: search.text.isEmpty
                                          ? null
                                          : IconButton(
                                              tooltip: tr('Wyczyść', 'Clear'),
                                              onPressed: () => reset(view),
                                              icon: const Icon(Icons.close)))),
                              const SizedBox(height: 10),
                              Wrap(spacing: 6, runSpacing: 2, children: [
                                for (final key in [
                                  'top',
                                  'new',
                                  if (signed) ...['mine', 'supported'],
                                  'done',
                                  if (api.account.isAdmin) 'pending'
                                ])
                                  ChoiceChip(
                                      key: ValueKey('ideas-$key'),
                                      showCheckmark: false,
                                      selected: key == view,
                                      label: Text(_label(context, key) +
                                          (key == 'pending'
                                              ? ' ($pending)'
                                              : '')),
                                      onSelected:
                                          busy ? null : (_) => reset(key))
                              ]),
                              const SizedBox(height: 12),
                              if (loading || busy)
                                const LinearProgressIndicator(),
                              if (notice != null)
                                Padding(
                                    padding: const EdgeInsets.symmetric(
                                        vertical: 10),
                                    child: Semantics(
                                        liveRegion: true,
                                        child: Text(notice!,
                                            style:
                                                theme.textTheme.titleSmall))),
                              if (error != null) ...[
                                Text(error!,
                                    style: TextStyle(
                                        color: theme.colorScheme.error)),
                                TextButton(
                                    onPressed: busy ? null : () => load(),
                                    child: Text(
                                        tr('Odśwież listę', 'Refresh list')))
                              ] else if (entries.isEmpty &&
                                  !loading &&
                                  !busy &&
                                  (draft == null || view == 'pending'))
                                Padding(
                                    padding: const EdgeInsets.symmetric(
                                        vertical: 18),
                                    child: Text(search.text.isNotEmpty
                                        ? tr('Brak wyników w tej kategorii.',
                                            'No matches in this category.')
                                        : switch (view) {
                                            'pending' => tr(
                                                'Nie ma pomysłów do oceny.',
                                                'Nothing to review.'),
                                            'mine' => tr(
                                                'Tutaj sprawdzisz status swoich propozycji.',
                                                'Track your suggestions here.'),
                                            'supported' => tr(
                                                'Tu znajdziesz pomysły, które popierasz.',
                                                'Ideas you support will appear here.'),
                                            'done' => tr(
                                                'Tu zobaczysz wprowadzone zmiany.',
                                                'Released improvements will appear here.'),
                                            _ => tr(
                                                'Jeszcze nie ma opublikowanych pomysłów.',
                                                'No ideas published yet.')
                                          })),
                              for (final x in entries) card(x),
                              if (more)
                                OutlinedButton(
                                    onPressed: busy || loading
                                        ? null
                                        : () => load(append: true),
                                    child:
                                        Text(tr('Pokaż więcej', 'Show more')))
                            ]))))));
  }
}

class _Compose extends StatefulWidget {
  const _Compose(this.area);
  final String area;
  @override
  State<_Compose> createState() => _ComposeState();
}

class _ComposeState extends State<_Compose> {
  late String area = widget.area;
  String kind = 'improvement';
  final title = TextEditingController(), body = TextEditingController();
  bool consent = false;
  final form = GlobalKey<FormState>();
  @override
  void dispose() {
    title.dispose();
    body.dispose();
    super.dispose();
  }

  String tr(String pl, String en) => context.tr(pl: pl, en: en);
  Future<void> checkExit(bool popped, IdeaDraft? result) async {
    if (popped) return;
    final leave = await showOwnerBoundDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
                scrollable: true,
                title: Text(tr('Porzucić pomysł?', 'Discard idea?')),
                content: Text(tr('Wpisana treść nie zostanie zapisana.',
                    'Your text will not be saved.')),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(ctx, false),
                      child: Text(tr('Wróć', 'Keep editing'))),
                  FilledButton(
                      onPressed: () => Navigator.pop(ctx, true),
                      child: Text(tr('Porzuć', 'Discard')))
                ]));
    if (mounted && leave == true) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final style = Theme.of(context).textTheme;
    return PopScope<IdeaDraft>(
        canPop: title.text.isEmpty && body.text.isEmpty,
        onPopInvokedWithResult: checkExit,
        child: Scaffold(
            appBar: workshopAppBar(context,
                title: Text(tr('Nowy pomysł', 'New idea'))),
            body: SafeArea(
                child: Align(
                    alignment: Alignment.topCenter,
                    child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 620),
                        child: SingleChildScrollView(
                            padding: const EdgeInsets.all(18),
                            keyboardDismissBehavior:
                                ScrollViewKeyboardDismissBehavior.onDrag,
                            child: Form(
                                key: form,
                                child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.stretch,
                                    children: [
                                      Text(
                                          tr('Czego potrzebujesz?',
                                              'What do you need?'),
                                          style: style.titleMedium),
                                      Wrap(spacing: 8, children: [
                                        for (final k in ['improvement', 'tool'])
                                          ChoiceChip(
                                              label: Text(_label(context, k)),
                                              selected: k == kind,
                                              onSelected: (_) =>
                                                  setState(() => kind = k))
                                      ]),
                                      const SizedBox(height: 14),
                                      DropdownButtonFormField<String>(
                                          initialValue: area,
                                          isExpanded: true,
                                          decoration: InputDecoration(
                                              labelText: tr('Obszar', 'Area')),
                                          items: [
                                            for (final k in ideaAreas)
                                              DropdownMenuItem(
                                                  value: k,
                                                  child:
                                                      Text(_label(context, k)))
                                          ],
                                          onChanged: (v) =>
                                              setState(() => area = v ?? area)),
                                      const SizedBox(height: 20),
                                      TextFormField(
                                          key: const Key('idea-title'),
                                          controller: title,
                                          maxLength: 90,
                                          onChanged: (_) => setState(() {}),
                                          textInputAction: TextInputAction.next,
                                          decoration: InputDecoration(
                                              labelText: tr('Krótki tytuł',
                                                  'Short title'),
                                              errorMaxLines: 3),
                                          validator: (s) => s!.trim().length <
                                                      5 ||
                                                  s.trim().length > 90
                                              ? tr('Wpisz od 5 do 90 znaków.',
                                                  'Enter 5 to 90 characters.')
                                              : null),
                                      const SizedBox(height: 8),
                                      TextFormField(
                                          key: const Key('idea-details'),
                                          controller: body,
                                          minLines: 4,
                                          maxLines: 10,
                                          maxLength: 900,
                                          onChanged: (_) => setState(() {}),
                                          decoration: InputDecoration(
                                              labelText: tr('Opis', 'Details'),
                                              alignLabelWithHint: true,
                                              errorMaxLines: 3,
                                              hintText: tr(
                                                  'Co utrudnia Ci pracę? Jak moglibyśmy pomóc?',
                                                  'What slows you down? How could we help?'),
                                              hintMaxLines: 5),
                                          validator: (s) => s!.trim().length <
                                                      12 ||
                                                  s.trim().length > 900
                                              ? tr('Wpisz od 12 do 900 znaków.',
                                                  'Enter 12 to 900 characters.')
                                              : null),
                                      Text(tr(
                                          'Pomiń dane osobowe, nazwy firm i szczegóły projektu. Błędy zgłaszaj w prywatnym formularzu.',
                                          'Leave out personal details, company names and project data. Use the private form for bugs.')),
                                      CheckboxListTile(
                                          key: const Key('idea-consent'),
                                          controlAffinity:
                                              ListTileControlAffinity.leading,
                                          contentPadding: EdgeInsets.zero,
                                          value: consent,
                                          onChanged: (v) => setState(
                                              () => consent = v ?? false),
                                          title: Text(
                                              tr('Zgadzam się na publiczne pokazanie treści po akceptacji, bez nazwy mojego konta.',
                                                  'I agree to publish this text after review without my account name.'),
                                              style: style.bodyMedium)),
                                      const SizedBox(height: 12),
                                      FilledButton(
                                          key: const Key('idea-submit'),
                                          onPressed: !consent
                                              ? null
                                              : () {
                                                  if (form.currentState!
                                                      .validate()) {
                                                    Navigator.pop(
                                                        context,
                                                        IdeaDraft(
                                                            title.text.trim(),
                                                            body.text.trim(),
                                                            area,
                                                            kind));
                                                  } else {
                                                    Scrollable.ensureVisible(
                                                        form.currentContext!,
                                                        duration:
                                                            const Duration(
                                                                milliseconds:
                                                                    200));
                                                  }
                                                },
                                          child: Text(tr('Wyślij do oceny',
                                              'Submit for review')))
                                    ]))))))));
  }
}

class _Decision extends StatefulWidget {
  const _Decision(this.item);
  final Idea item;
  @override
  State<_Decision> createState() => _DecisionState();
}

class _DecisionState extends State<_Decision> {
  late final note = TextEditingController(text: widget.item.response);
  late String? status =
      widget.item.status == 'pending' ? null : widget.item.status;
  @override
  void dispose() {
    note.dispose();
    super.dispose();
  }

  String tr(String pl, String en) => context.tr(pl: pl, en: en);
  @override
  Widget build(BuildContext context) {
    final x = widget.item;
    final review = x.status == 'pending';
    final needed = status == 'declined' || status == 'done';
    final style = Theme.of(context).textTheme;
    return Scaffold(
        appBar: workshopAppBar(context,
            title: Text(tr('Ocena pomysłu', 'Review idea'))),
        body: SafeArea(
            child: Align(
                alignment: Alignment.topCenter,
                child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 620),
                    child:
                        ListView(padding: const EdgeInsets.all(18), children: [
                      Text(
                          '${_label(context, x.area)} · ${_label(context, x.kind)}',
                          style: style.labelLarge),
                      const SizedBox(height: 8),
                      Text(x.title, style: style.titleLarge),
                      const SizedBox(height: 8),
                      Text(x.description, style: style.bodyLarge),
                      const Divider(height: 30),
                      Text(
                          review
                              ? tr(
                                  'Sprawdź dane prywatne i duplikaty przed publikacją.',
                                  'Check for private data and duplicates before publishing.')
                              : tr('Wybierz status', 'Choose status'),
                          style: style.titleMedium),
                      Wrap(spacing: 8, children: [
                        for (final k in [
                          'open',
                          if (!review) ...['planned', 'working', 'done'],
                          'declined'
                        ])
                          ChoiceChip(
                              key: Key('decision-$k'),
                              selected: k == status,
                              onSelected: (_) => setState(() => status = k),
                              label: Text(review && k == 'open'
                                  ? tr('Opublikuj', 'Publish')
                                  : _label(context, k)))
                      ]),
                      const SizedBox(height: 16),
                      Text(status == 'declined'
                          ? tr(
                              'Pomysł i uzasadnienie zobaczy tylko autor w „Moje”. Głosy zostaną usunięte.',
                              'Only the author will see the idea and reason in Mine. Votes will be removed.')
                          : status == 'done'
                              ? tr(
                                  'Podaj wersję i gdzie znaleźć zmianę. Odpowiedź będzie publiczna.',
                                  'Include the version and where to find the change. The reply will be public.')
                              : tr(
                                  'Po publikacji odpowiedź będzie widoczna dla wszystkich.',
                                  'After publication your reply will be public.')),
                      const SizedBox(height: 14),
                      TextField(
                          controller: note,
                          minLines: 3,
                          maxLines: 8,
                          maxLength: 400,
                          onChanged: (_) => setState(() {}),
                          decoration: InputDecoration(
                              labelText: tr('Odpowiedź', 'Reply') +
                                  (needed ? ' *' : ''),
                              alignLabelWithHint: true,
                              helperMaxLines: 3,
                              helperText: needed
                                  ? tr('Wymagane co najmniej 3 znaki.',
                                      'At least 3 characters required.')
                                  : null)),
                      const SizedBox(height: 8),
                      FilledButton(
                          key: const Key('decision-save'),
                          onPressed: status == null ||
                                  note.text.trim().length > 400 ||
                                  needed && note.text.trim().length < 3
                              ? null
                              : () => Navigator.pop(
                                  context, (status!, note.text.trim())),
                          child: Text(review && status == 'open'
                              ? tr('Opublikuj pomysł', 'Publish idea')
                              : tr('Zapisz decyzję', 'Save decision')))
                    ])))));
  }
}
