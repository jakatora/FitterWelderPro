import 'package:flutter/material.dart';

import '../feedback/feedback_signal.dart';
import '../feedback/feedback_store.dart';
import '../feedback/feedback_uploader.dart';
import '../i18n/app_language.dart';
import '../widgets/workshop_app_bar.dart';

class ProductFeedbackTile extends StatelessWidget {
  const ProductFeedbackTile({super.key});

  @override
  Widget build(BuildContext context) => Card(
        child: ListTile(
          leading: const Icon(Icons.lightbulb_outline),
          title: Text(context.tr(pl: 'Pomysł lub problem', en: 'Ideas and issues')),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => Navigator.push(context,
              MaterialPageRoute(builder: (_) => const ProductFeedbackScreen())),
        ),
      );
}

class ProductFeedbackScreen extends StatefulWidget {
  const ProductFeedbackScreen({super.key, this.sendReport});

  final Future<UploadOutcome> Function(String id)? sendReport;

  @override
  State<ProductFeedbackScreen> createState() => _ProductFeedbackScreenState();
}

class _ProductFeedbackScreenState extends State<ProductFeedbackScreen> {
  final _text = TextEditingController();
  final _form = GlobalKey<FormState>();
  bool _problem = false;
  bool _busy = false;
  String? _notice;
  String? _receipt;
  List<FeedbackSignal> _pending = [];

  @override
  void initState() {
    super.initState();
    _reload();
  }

  Future<void> _reload() async {
    final items = await FeedbackStore.instance.list();
    if (mounted) {
      setState(() => _pending = items
          .where((s) =>
              s.isExplicit &&
              (s.tool == 'home.idea' || s.tool == 'home.problem'))
          .toList());
    }
  }

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  Future<void> _send([FeedbackSignal? pending]) async {
    if (_busy || (pending == null && !_form.currentState!.validate())) return;
    final signal = pending ??
        FeedbackSignal.create(
            kind: FeedbackKind.explicit,
            text: _text.text.trim(),
            tool: _problem ? 'home.problem' : 'home.idea',
            lang: context.language);
    setState(() {
      _busy = true;
      _notice = null;
      _receipt = null;
    });
    try {
      if (pending == null) {
        if (!await FeedbackStore.instance.add(signal)) {
          if (mounted) {
            setState(() => _notice = context.tr(
                pl: 'Nie udało się zapisać zgłoszenia. Treść pozostała w formularzu.',
                en: 'Could not save your feedback. Your text is still in the form.'));
          }
          return;
        }
        if (mounted) _text.clear();
      }
      final send = widget.sendReport ?? FeedbackUploader.instance.sendExplicit;
      final result = await send(signal.id);
      if (!mounted) return;
      if (result.sent == 1) {
        setState(() => _receipt = signal.id.substring(0, 8));
      } else if (result.status == UploadStatus.rateLimited) {
        setState(() => _notice = context.tr(
            pl: 'Osiągnięto dzienny limit wysyłki. Zgłoszenie jest zapisane. Spróbuj ponownie jutro.',
            en: 'The daily sending limit was reached. Your report is saved. Try again tomorrow.'));
      } else {
        setState(() => _notice = context.tr(
            pl: 'Brak potwierdzenia odbioru. Zgłoszenie czeka poniżej na ponowienie.',
            en: 'Receipt not confirmed. You can retry the saved report below.'));
      }
    } finally {
      await _reload();
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _reviewPending(FeedbackSignal item) async {
    if (_busy) return;
    final remove = await showDialog<bool>(
        context: context,
        builder: (dialog) => AlertDialog(
              scrollable: true,
              title: Text(dialog.tr(pl: 'Oczekujące zgłoszenie', en: 'Pending report')),
              content: SelectableText(item.text),
              actions: [
                TextButton(
                    onPressed: () => Navigator.pop(dialog, false),
                    child: Text(dialog.tr(pl: 'Zamknij', en: 'Close'))),
                TextButton(
                    onPressed: () => Navigator.pop(dialog, true),
                    child: Text(dialog.tr(pl: 'Usuń z kolejki', en: 'Remove from queue'))),
              ],
            ));
    if (remove != true || !mounted || _busy) return;
    setState(() => _busy = true);
    try {
      final removed = await FeedbackStore.instance.remove(item.id);
      if (!mounted) return;
      setState(() {
        _receipt = null;
        _notice = removed ? null : context.tr(
            pl: 'Nie udało się usunąć zgłoszenia. Sprawdź listę i spróbuj ponownie.',
            en: 'Could not remove the report. Check the list and try again.');
      });
      await _reload();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final tr = context.tr;
    final colors = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: workshopAppBar(context,
          title: Text(tr(pl: 'Pomysł lub problem', en: 'Ideas and issues'))),
      body: SafeArea(
          child: Center(
              child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 620),
                  child: ListView(padding: const EdgeInsets.all(20), children: [
                    Text(
                        tr(
                            pl: 'Co możemy poprawić?',
                            en: 'What could work better?'),
                        style: Theme.of(context).textTheme.headlineSmall),
                    const SizedBox(height: 8),
                    Text(tr(
                        pl: 'Treść trafi prywatnie do właściciela aplikacji, również e-mailem. Możesz wysłać zgłoszenie bez konta.',
                        en: 'Your feedback goes privately to the app owner, including by email. You can send it without an account.')),
                    const SizedBox(height: 20),
                    SegmentedButton<bool>(
                        segments: [
                          ButtonSegment(
                              value: false,
                              icon: const Icon(Icons.lightbulb_outline),
                              label: Text(tr(pl: 'Pomysł', en: 'Idea'))),
                          ButtonSegment(
                              value: true,
                              icon: const Icon(Icons.build_outlined),
                              label: Text(tr(pl: 'Problem', en: 'Issue'))),
                        ],
                        selected: {
                          _problem
                        },
                        onSelectionChanged: _busy
                            ? null
                            : (v) => setState(() {
                                  _problem = v.single;
                                  _notice = null;
                                  _receipt = null;
                                })),
                    const SizedBox(height: 20),
                    Form(
                        key: _form,
                        child: TextFormField(
                            controller: _text,
                            enabled: !_busy,
                            minLines: 4,
                            maxLines: 8,
                            maxLength: kFeedbackTextMax,
                            decoration: InputDecoration(
                                alignLabelWithHint: true,
                                labelText: _problem
                                    ? tr(
                                        pl: 'Co działa źle?',
                                        en: 'What went wrong?')
                                    : tr(
                                        pl: 'Czego Ci brakuje?',
                                        en: 'What would help you?'),
                                hintText: _problem
                                    ? tr(
                                        pl:
                                            'Opisz, co zrobiłeś i co zobaczyłeś.',
                                        en:
                                            'Describe what you did and what happened.')
                                    : tr(
                                        pl:
                                            'Opisz sytuację z pracy, w której przydałaby się ta funkcja.',
                                        en:
                                            'Describe a job where this feature would help.')),
                            validator: (v) => (v ?? '').trim().isEmpty
                                ? tr(
                                    pl: 'Wpisz treść zgłoszenia.',
                                    en: 'Enter your feedback.')
                                : null)),
                    if (_notice != null)
                      Semantics(
                          liveRegion: true,
                          child: Text(_notice!,
                              style: TextStyle(color: colors.error))),
                    if (_receipt != null)
                      Semantics(
                          liveRegion: true,
                          child: ListTile(
                              contentPadding: EdgeInsets.zero,
                              leading: const Icon(Icons.check_circle_outline),
                              title: Text(tr(
                                  pl: 'Zgłoszenie przyjęte',
                                  en: 'Feedback received')),
                              subtitle: Text(tr(
                                  pl: 'Numer zgłoszenia: $_receipt',
                                  en: 'Reference: $_receipt')))),
                    FilledButton.icon(
                        onPressed: _busy ? null : () => _send(),
                        icon: const Icon(Icons.send_outlined),
                        label: Text(_busy
                            ? tr(pl: 'Wysyłanie…', en: 'Sending…')
                            : tr(
                                pl: 'Wyślij prywatnie', en: 'Send privately'))),
                    if (_pending.isNotEmpty) ...[
                      const SizedBox(height: 24),
                      Text(
                          tr(
                              pl: 'Oczekujące na wysłanie',
                              en: 'Pending feedback'),
                          style: Theme.of(context).textTheme.titleMedium),
                      for (final item in _pending)
                        ListTile(
                            contentPadding: EdgeInsets.zero,
                            onTap: _busy ? null : () => _reviewPending(item),
                            title: Text(item.text,
                                maxLines: 3, overflow: TextOverflow.ellipsis),
                            trailing: IconButton(
                                tooltip: tr(pl: 'Ponów wysyłkę', en: 'Retry'),
                                icon: const Icon(Icons.refresh),
                                onPressed: _busy ? null : () => _send(item))),
                    ]
                  ])))),
    );
  }
}
