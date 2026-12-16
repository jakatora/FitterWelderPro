import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:file_picker/file_picker.dart';
import 'package:image_picker/image_picker.dart' show XFile;
import '../services/board_photo.dart' show prepareBoardPhoto;
import '../feedback/private_photo_preview.dart';

import '../config/app_version.dart';
import '../features/ideas/idea_board.dart';
import '../feedback/feedback_signal.dart';
import '../feedback/private_report_details.dart';
import '../feedback/feedback_store.dart';
import '../feedback/feedback_uploader.dart';
import '../i18n/app_language.dart';
import '../widgets/workshop_app_bar.dart';
import '../widgets/local_record_scope.dart';
import '../widgets/account_session_popup.dart';

class ProductFeedbackTile extends StatelessWidget {
  const ProductFeedbackTile({super.key});

  @override
  Widget build(BuildContext context) => Card(
        child: ListTile(
          leading: const Icon(Icons.lightbulb_outline),
          title: Text(
              context.tr(pl: 'Pomysł lub problem', en: 'Ideas and issues')),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => Navigator.push(context,
              MaterialPageRoute(builder: (_) => const ProductFeedbackScreen())),
        ),
      );
}

class ProductFeedbackScreen extends StatelessWidget {
  const ProductFeedbackScreen(
      {super.key,
      this.sendReport,
      this.module,
      this.initialProblem = false,
      this.parameters = const []})
      : _copyText = null, _copyTool = null;

  const ProductFeedbackScreen._copy({
    required this.sendReport,
    required this.module,
    required String tool,
    required String text,
  })  : _copyText = text,
        _copyTool = tool,
        initialProblem = tool == 'home.problem',
        parameters = const [];

  final List<String> parameters;

  final String? _copyText, _copyTool;

  final ({String id, String name})? module;
  final bool initialProblem;

  final Future<UploadOutcome> Function(String id)? sendReport;

  @override
  Widget build(BuildContext context) => LocalRecordScope(
        restartOnAccountChange: false,
        builder: (_, session) => _PrivateReportForm(this, session),
      );
}

class _PrivateReportForm extends StatefulWidget {
  const _PrivateReportForm(this.input, this.session);
  final ProductFeedbackScreen input;
  final LocalRecordSession session;

  @override
  State<_PrivateReportForm> createState() => _ProductFeedbackScreenState();
}

class _ProductFeedbackScreenState extends State<_PrivateReportForm> {
  bool get _active => mounted && widget.session.isCurrent;
  final _text = TextEditingController();
  bool _confirmingExit = false;
  Uint8List? _photo;
  Set<String> _photoIds = {};

  Future<void> _pickPhoto() async {
    if (_busy || !_active) return;
    _focus.unfocus();
    setState(() => _busy = true);
    try {
      final result = await FilePicker.platform.pickFiles(type: FileType.image);
      if (result == null || !_active) return;
      final path = result.files.single.path;
      if (path == null) throw const FormatException();
      final bytes = await prepareBoardPhoto(XFile(path));
      if (_active) {
        setState(() {
          _photo = bytes;
          _notice = _receipt = _retryId = null;
        });
      }
    } catch (_) {
      if (_active) {
        setState(() => _notice = context.tr(pl: 'Wybierz czytelne zdjęcie do 32 MB.',
            en: 'Choose a readable photo up to 32 MB.'));
        _showResult();
      }
    } finally {
      if (_active) setState(() => _busy = false);
    }
  }

  Future<void> _confirmExit() async {
    if (_confirmingExit || _busy || (_text.text.trim().isEmpty && _photo == null)) return;
    _confirmingExit = true;
    _focus.unfocus();
    try {
      final discard = await showOwnerBoundDialog<bool>(
        context: context,
        builder: (dialog) => AlertDialog(
          scrollable: true,
          insetPadding:
              const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
          title: Text(
              dialog.tr(pl: 'Porzucić zgłoszenie?', en: 'Discard feedback?')),
          content: Text(dialog.tr(
              pl: 'Niewysłana treść i wybrane zdjęcie znikną z formularza.',
              en: 'Leaving clears the unsent message and any selected photo from the form.')),
          actions: [
            TextButton(
              style: TextButton.styleFrom(
                  foregroundColor: Theme.of(dialog).colorScheme.error),
              onPressed: () => Navigator.pop(dialog, true),
              child: Text(dialog.tr(pl: 'Porzuć', en: 'Discard')),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialog, false),
              child: Text(dialog.tr(pl: 'Pisz dalej', en: 'Keep writing')),
            ),
          ],
        ),
      );
      if (!mounted ||
          !widget.session.isCurrent ||
          ModalRoute.isCurrentOf(context) != true) {
        return;
      }
      if (discard == true) {
        Navigator.of(context).pop();
      } else {
        _focus.requestFocus();
      }
    } finally {
      _confirmingExit = false;
    }
  }

  final _focus = FocusNode();
  final _statusAnchor = GlobalKey();
  final _scroll = ScrollController();
  String? _retryId;
  Set<String> _blocked = {};
  int _loadVersion = 0;
  final _field = GlobalKey<FormFieldState<String>>();
  late String _tool = widget.input._copyTool ??
      (widget.input.initialProblem ? 'home.problem' : 'home.idea');
  bool get _problem => _tool == 'home.problem';
  bool get _missing => _tool == 'home.tool';
  // Mail delivery depends on the private report category. The owner sees the
  // report text, so include the public catalog name in the message itself.
  String get _prefix =>
      widget.input.module == null ? '' : '[${widget.input.module!.name}]\n';
  int get _limit => kFeedbackTextMax - _prefix.length;
  bool _busy = false;
  String? _notice;
  String? _receipt;
  List<FeedbackSignal> _pending = [];

  @override
  void initState() {
    super.initState();
    if (widget.input._copyText case final String text) {
      _text.text = text;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_active) _focus.requestFocus();
      });
    }
    _reload();
  }

  Future<void> _reload() async {
    if (!_active) return;
    final version = ++_loadVersion;
    final items = await FeedbackStore.instance.list();
    if (!_active) return;
    final blocked = await FeedbackStore.instance.blockedIds();
    if (!_active) return;
    final photoIds = await FeedbackStore.instance.photoIds();
    if (_active && version == _loadVersion) {
      setState(() {
        _blocked = blocked;
        _photoIds = photoIds;
        _pending = items
            .where((s) =>
                s.isExplicit &&
                (widget.input.module == null ||
                    widget.input.module!.id == s.skill) &&
                privateReportTools.contains(s.tool))
            .toList();
      });
    }
  }

  void _showResult() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_active || !_scroll.hasClients || _busy) return;
      final anchor = _statusAnchor.currentContext;
      if (anchor != null) {
        Scrollable.ensureVisible(anchor,
            alignment: .55, duration: const Duration(milliseconds: 180));
      } else if (_scroll.offset > 0) {
        // A retry can start far down a long queue, outside the list's cache.
        _scroll.jumpTo(0);
        WidgetsBinding.instance.addPostFrameCallback((_) {
          final result = _statusAnchor.currentContext;
          if (_active && result != null) {
            Scrollable.ensureVisible(result, alignment: .55);
          }
        });
      }
    });
  }

  @override
  void dispose() {
    _scroll.dispose();
    _focus.dispose();
    _text.dispose();
    super.dispose();
  }

  Future<void> _details() async {
    if (!_active || _busy) return;
    _focus.unfocus();
    final body = await showOwnerBoundDialog<String>(
      context: context,
      builder: (_) => PrivateReportDetails(
        original: _text.text.trim(),
        prefix: _prefix,
        problem: _problem,
        parameters: widget.input.parameters,
      ),
    );
    if (!mounted || !widget.session.isCurrent || body == null) return;
    setState(() {
      _text.value = TextEditingValue(
          text: body, selection: TextSelection.collapsed(offset: body.length));
      _notice = _receipt = _retryId = null;
    });
    _field.currentState?.validate();
    if (_field.currentContext case final field?) {
      if (field.mounted) Scrollable.ensureVisible(field, alignment: .35);
    }
  }

  Future<void> _send([FeedbackSignal? pending]) async {
    if (!_active || _busy) return;
    if (pending == null && !(_field.currentState?.validate() ?? false)) {
      _focus.requestFocus();
      return;
    }
    _focus.unfocus();
    final signal = pending ??
        FeedbackSignal.create(
            kind: FeedbackKind.explicit,
            text: '$_prefix${_text.text.trim()}',
            skill: widget.input.module?.id,
            tool: _tool,
            lang: context.language);
    setState(() {
      _busy = true;
      _retryId = null;
      _notice = null;
      _receipt = null;
    });
    try {
      final previous = pending == null ? null : await FeedbackStore.instance.photoFor(signal);
      if (!mounted || !widget.session.isCurrent) return;
      if (pending != null && previous == null) {
        setState(() => _notice = context.tr(pl:'Sprawdź kolejkę zgłoszeń.',en:'Check the report queue.'));
        return;
      }
      final bytes = pending == null ? _photo : previous?.bytes;
      if (pending != null && (previous?.attached == true || _photoIds.contains(signal.id)) && bytes == null) {
        setState(() {
          _blocked = {..._blocked, signal.id};
          _notice = context.tr(pl:'Brakuje zdjęcia. Otwórz zgłoszenie i popraw kopię.',
              en:'Photo unavailable. Open the report and edit a copy.');
        });
        await FeedbackStore.instance.markBlocked([signal.id]);
        return;
      }
      if (bytes != null) {
        final approved = await Navigator.of(context).push(ownerBoundPageRoute<bool>(
          builder: (_) => PrivatePhotoPreview(data: bytes, text: signal.sanitized().text),
        ));
        if (!_active || approved != true) return;
      }
      if (pending == null) {
        if (!await FeedbackStore.instance.add(signal, approvedPhoto: bytes)) {
          if (_active) {
            setState(() => _notice = bytes != null
                ? context.tr(
                    pl: 'Nie zapisano zgłoszenia. Tekst i zdjęcie są w formularzu. Sprawdź wolne miejsce lub usuń zdjęcie i spróbuj ponownie.',
                    en: 'Report not saved. Your text and photo are still here. Check free space or remove the photo and try again.')
                : context.tr(
                    pl: 'Nie udało się zapisać zgłoszenia. Treść pozostała w formularzu.',
                    en: 'Could not save your feedback. Your text is still in the form.'));
          }
          return;
        }
        if (!_active) return;
        _photo = null;
        _text.clear();
      }
      final send =
          widget.input.sendReport ?? FeedbackUploader.instance.sendExplicit;
      UploadOutcome result;
      try {
        result = await send(signal.id);
      } catch (_) {
        result = const UploadOutcome(status: UploadStatus.serverError);
      }
      if (!_active) return;
      if (result.sent == 1) {
        setState(() => _receipt = signal.id.substring(0, 8));
      } else if (result.status == UploadStatus.rateLimited) {
        setState(() => _notice = context.tr(
            pl: 'Osiągnięto dzienny limit wysyłki. Zgłoszenie jest zapisane. Spróbuj ponownie jutro.',
            en: 'The daily sending limit was reached. Your report is saved. Try again tomorrow.'));
      } else if (result.status == UploadStatus.blocked || result.blocked > 0) {
        setState(() => _notice = context.tr(
            pl: 'Zgłoszenie odrzucone. Otwórz je na liście, aby poprawić treść.',
            en: 'This report was rejected. Open the queued report to review its content.'));
      } else if (result.status == UploadStatus.notFound) {
        setState(() => _notice = context.tr(
            pl: 'Tego zgłoszenia nie ma już w kolejce.',
            en: 'This report is no longer in the queue.'));
      } else {
        setState(() {
          _retryId = signal.id;
          _notice = context.tr(
              pl: 'Brak potwierdzenia odbioru. Zgłoszenie zapisano na urządzeniu.',
              en: 'Delivery not confirmed. Your report is saved on this device.');
        });
      }
    } finally {
      await _reload();
      if (_active) {
        setState(() => _busy = false);
        _showResult();
      }
    }
  }

  // A module report always starts with its public catalog label. The saved
  // language can differ from the current one. Keep any tags in the body.
  String _copyBody(FeedbackSignal item) {
    if (item.skill == null) return item.text;
    return item.text.replaceFirst(RegExp(r'^\[[^\r\n]+\]\r?\n'), '');
  }

  Future<void> _reviewPending(FeedbackSignal item) async {
    if (!_active || _busy) return;
    final id = item.skill;
    final sameForm = widget.input.module?.id == id;
    final catalog = context.getInheritedWidgetOfExactType<ToolFeedbackScope>();
    final moduleLabel = !sameForm && widget.input.module == null && id != null
        ? id == 'tool_search'
            ? context.tr(pl: 'Wyszukiwarka narzędzi', en: 'Tool search')
            : catalog?.label(context, id)
        : null;
    final canCopy = _blocked.contains(item.id) &&
        (moduleLabel != null || (sameForm && _text.text.trim().isEmpty && _photo == null));
    final action = await showOwnerBoundDialog<String>(
        context: context,
        builder: (dialog) => AlertDialog(
              scrollable: true,
              title: Text(_blocked.contains(item.id)
                  ? dialog.tr(pl: 'Odrzucone zgłoszenie', en: 'Rejected report')
                  : dialog.tr(
                      pl: 'Oczekujące zgłoszenie', en: 'Pending report')),
              content: SelectableText(item.text),
              actions: [
                TextButton(
                    onPressed: () => Navigator.pop(dialog),
                    child: Text(dialog.tr(pl: 'Zamknij', en: 'Close'))),
                if (canCopy)
                  FilledButton(
                    onPressed: () => Navigator.pop(dialog, 'copy'),
                    child:
                        Text(dialog.tr(pl: 'Popraw kopię', en: 'Edit a copy')),
                  ),
                TextButton(
                    onPressed: () => Navigator.pop(dialog, 'remove'),
                    child: Text(dialog.tr(
                        pl: 'Usuń z kolejki', en: 'Remove from queue'))),
              ],
            ));
    if (action == null || !mounted || !widget.session.isCurrent || _busy) {
      return;
    }
    if (action == 'copy') {
      // Preserve the original and its reference. Only an explicit submission
      // of the corrected copy can create a new report.
      if (!canCopy) return;
      if (id != null && moduleLabel != null) {
        // Leave the home draft and its category untouched underneath.
        await Navigator.of(context).push(ownerBoundPageRoute<void>(
          builder: (_) => ProductFeedbackScreen._copy(
            module: (id: id, name: moduleLabel),
            tool: item.tool!,
            sendReport: widget.input.sendReport,
            text: _copyBody(item),
          ),
        ));
        if (_active) await _reload();
        return;
      }
      if (!sameForm || _text.text.trim().isNotEmpty) return;
      setState(() {
        _tool = item.tool!;
        _receipt = null;
        _retryId = null;
        _notice = null;
        _text.text = _copyBody(item);
      });
      _scroll.jumpTo(0);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_active) _focus.requestFocus();
      });
      return;
    }
    if (action != 'remove') return;
    setState(() => _busy = true);
    try {
      final removed = await FeedbackStore.instance.remove(item.id);
      if (!_active) return;
      setState(() {
        _receipt = null;
        _retryId = null;
        _notice = removed
            ? null
            : context.tr(
                pl: 'Nie udało się usunąć zgłoszenia. Sprawdź listę i spróbuj ponownie.',
                en: 'Could not remove the report. Check the list and try again.');
      });
      await _reload();
    } finally {
      if (_active) setState(() => _busy = false);
    }
  }

  Iterable<Widget> _queueSection({required bool rejected}) sync* {
    final items =
        _pending.where((item) => _blocked.contains(item.id) == rejected);
    if (items.isEmpty) return;
    final tr = context.tr;
    yield const SizedBox(height: 24);
    yield Text(
      rejected
          ? tr(pl: 'Do poprawy', en: 'Needs revision')
          : tr(pl: 'Oczekujące na wysłanie', en: 'Pending feedback'),
      style: Theme.of(context).textTheme.titleMedium,
    );
    for (final item in items) {
      yield ListTile(
          contentPadding: EdgeInsets.zero,
          onTap: _busy ? null : () => _reviewPending(item),
          leading: _photoIds.contains(item.id) ? const Icon(Icons.image_outlined) : null,
          title: Text(item.text, maxLines: 3, overflow: TextOverflow.ellipsis),
          subtitle: Text(rejected
              ? tr(pl: 'Treść odrzucona', en: 'Content rejected')
              : item.tool == 'home.tool'
                  ? tr(pl: 'Rodzaj • brakujące narzędzie', en: 'Pending tool request')
              : item.tool == 'home.idea'
                  ? tr(pl: 'Rodzaj • pomysł', en: 'Pending idea')
                  : tr(pl: 'Rodzaj • problem', en: 'Pending issue')),
          trailing: rejected
              ? Icon(Icons.error_outline,
                  color: Theme.of(context).colorScheme.error)
              : IconButton(
                  tooltip: tr(pl: 'Ponów wysyłkę', en: 'Retry'),
                  icon: const Icon(Icons.refresh),
                  onPressed: _busy ? null : () => _send(item)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final tr = context.tr;
    final colors = Theme.of(context).colorScheme;
    final retry = _pending
        .where((item) => item.id == _retryId && !_blocked.contains(item.id))
        .firstOrNull;
    final page = Scaffold(
      appBar: workshopAppBar(context,
          title: Text(tr(pl: 'Pomysł lub problem', en: 'Ideas and issues'))),
      body: SafeArea(
          child: Center(
              child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 620),
                  child: ListView(
                      controller: _scroll,
                      padding: const EdgeInsets.all(20),
                      children: [
                        LayoutBuilder(builder: (context, constraints) {
                          final label = Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                if (widget.input.module case final module?) ...[
                                  DecoratedBox(
                                    decoration: BoxDecoration(
                                      color: colors.primaryContainer,
                                      borderRadius: BorderRadius.circular(14),
                                    ),
                                    child: Padding(
                                      padding: const EdgeInsets.all(14),
                                      child: Row(children: [
                                        Icon(Icons.build_circle_outlined,
                                            color: colors.onPrimaryContainer),
                                        const SizedBox(width: 12),
                                        Expanded(
                                            child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            Text(
                                                tr(
                                                    pl: 'Moduł • v$kAppVersion',
                                                    en:
                                                        'Module • v$kAppVersion'),
                                                style: Theme.of(context)
                                                    .textTheme
                                                    .bodySmall
                                                    ?.copyWith(
                                                        color: colors
                                                            .onPrimaryContainer)),
                                            Text(module.name,
                                                style: Theme.of(context)
                                                    .textTheme
                                                    .titleMedium
                                                    ?.copyWith(
                                                        color: colors
                                                            .onPrimaryContainer)),
                                          ],
                                        )),
                                      ]),
                                    ),
                                  ),
                                ] else
                                  Text(
                                      tr(
                                          pl: 'Prywatnie do zespołu',
                                          en: 'Private feedback'),
                                      style: Theme.of(context)
                                          .textTheme
                                          .titleMedium),
                              ]);
                          if (widget.input._copyText != null) return label;
                          final ideas = OutlinedButton.icon(
                            key: const Key('community-ideas'),
                            onPressed: _busy
                                ? null
                                : () {
                                    _focus.unfocus();
                                    final hasDraft = _text.text.trim().isNotEmpty || _photo != null;
                                    Navigator.of(context).push(MaterialPageRoute(
                                      builder: (_) => IdeaBoard(
                                        moduleId: widget.input.module?.id,
                                        hasPrivateDraft: hasDraft,
                                      ),
                                    ));
                                  },
                            icon: const Icon(Icons.how_to_vote_outlined),
                            label: Text(tr(
                                pl: 'Pomysły społeczności',
                                en: 'Community ideas')),
                          );
                          if (constraints.maxWidth >= 520 &&
                              MediaQuery.textScalerOf(context).scale(16) <=
                                  18) {
                            return Row(children: [
                              Expanded(child: label),
                              const SizedBox(width: 12),
                              ideas
                            ]);
                          }
                          return Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                ideas,
                                const SizedBox(height: 16),
                                label,
                              ]);
                        }),
                        const SizedBox(height: 12),
                        Wrap(
                          spacing: 8,
                          runSpacing: 4,
                          children: [
                            for (final (key, label) in [
                              ('home.idea', tr(pl: 'Pomysł', en: 'Idea')),
                              ('home.problem', tr(pl: 'Problem', en: 'Issue')),
                              ('home.tool', tr(pl: 'Brak narzędzia', en: 'Missing tool')),
                            ])
                              ChoiceChip(
                                key: ValueKey(key),
                                label: Text(label),
                                selected: _tool == key,
                                showCheckmark: true,
                                onSelected: _busy ? null : (_) => setState(() {
                                  _tool = key;
                                  _retryId = _notice = _receipt = null;
                                }),
                              ),
                          ],
                        ),
                        const SizedBox(height: 20),
                        TextFormField(
                            key: _field,
                            focusNode: _focus,
                            onChanged: (_) {
                              if (_field.currentState?.hasError == true) {
                                _field.currentState!.validate();
                              }
                              if (_receipt != null || _notice != null) {
                                setState(() {
                                  _receipt = null;
                                  _notice = null;
                                  _retryId = null;
                                });
                              }
                            },
                            controller: _text,
                            enabled: !_busy,
                            minLines: 3,
                            maxLines: 8,
                            maxLength: _limit,
                            decoration: InputDecoration(
                                alignLabelWithHint: true,
                                floatingLabelBehavior: FloatingLabelBehavior
                                    .always,
                                hintMaxLines: 6,
                                errorMaxLines: 6,
                                labelText: _missing
                                    ? tr(pl: 'Jakiego narzędzia brakuje?', en: 'Which tool is missing?')
                                    : _problem
                                    ? tr(
                                        pl: 'Co działa źle?',
                                        en: 'What went wrong?')
                                    : tr(
                                        pl: 'Czego Ci brakuje?',
                                        en: 'What would help you?'),
                                hintText: _missing
                                    ? tr(pl: 'Co chcesz obliczyć? Podaj dane, jednostki i potrzebny wynik.',
                                        en: 'What do you need to calculate? Include inputs, units and the result you need.')
                                    : _problem
                                    ? tr(
                                        pl:
                                            'Co się stało? Jakiego wyniku oczekujesz?',
                                        en:
                                            'Describe what you did and what happened.')
                                    : tr(
                                        pl: 'Co ułatwiłoby Ci pracę?',
                                        en: 'Describe a job where this feature would help.')),
                            validator: (v) {
                              final value = (v ?? '').trim();
                              if (value.isEmpty) {
                                return tr(
                                    pl: 'Wpisz treść zgłoszenia.',
                                    en: 'Enter your feedback.');
                              }
                              if (value.length > _limit) {
                                return tr(
                                    pl: 'Skróć tekst. Niektóre znaki zajmują więcej miejsca.',
                                    en: 'Shorten the message. Some characters take more space.');
                              }
                              return null;
                            }),
                        Wrap(alignment: WrapAlignment.center, spacing: 8, children: [
                        TextButton.icon(
                          key: const Key('report-details'),
                          onPressed: _busy ? null : _details,
                          icon: const Icon(Icons.tune),
                          label: Text(tr(
                              pl: 'Parametry i podgląd',
                              en: 'Details and preview')),
                        ),
                          if (_photo == null)
                          TextButton.icon(
                            key: const Key('report-photo-add'),
                            onPressed: _busy ? null : _pickPhoto,
                            icon: const Icon(Icons.add_photo_alternate_outlined),
                            label: Text(tr(pl:'Dodaj zdjęcie',en:'Add photo')),
                          ),
                        ]),
                        if (_photo case final image?)
                          ListTile(
                            contentPadding: EdgeInsets.zero,
                            leading: Image.memory(image, width: 52, height: 52, fit: BoxFit.contain),
                            title: Text(tr(pl:'Zdjęcie do sprawdzenia',en:'Photo to review')),
                            trailing: IconButton(
                              key: const Key('report-photo-remove'),
                              tooltip: tr(pl:'Usuń zdjęcie',en:'Remove photo'),
                              onPressed: _busy ? null : () => setState(() => _photo = null),
                              icon: const Icon(Icons.close),
                            ),
                          ),
                        Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Icon(Icons.lock_outline,
                                  color: colors.onSurfaceVariant, size: 18),
                              const SizedBox(width: 8),
                              Expanded(
                                  child: Text(
                                      _photo != null ? tr(pl:'Zdjęcie tylko dla administratora. Treść trafi też e-mailem.',
                                          en:'Photo for admin only. Text also goes by email.') : tr(
                                          pl:
                                              'Prywatnie do właściciela, także e-mailem. Bez logowania.',
                                          en:
                                              'Privately to the owner, also by email. No login needed.'),
                                      style: Theme.of(context)
                                          .textTheme
                                          .bodyMedium)),
                            ]),
                        const SizedBox(height: 8),
                        if (_notice != null)
                          Padding(
                            key: _statusAnchor,
                            padding: const EdgeInsets.only(bottom: 12),
                            child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  Semantics(
                                    liveRegion: true,
                                    child: Text(_notice!,
                                        style: TextStyle(color: colors.error)),
                                  ),
                                  if (retry != null &&
                                      _text.text.trim().isEmpty) ...[
                                    const SizedBox(height: 8),
                                    FilledButton.icon(
                                        key: const ValueKey(
                                            'feedback-retry-latest'),
                                        onPressed:
                                            _busy ? null : () => _send(retry),
                                        icon: const Icon(Icons.refresh),
                                        label: Text(tr(
                                            pl: 'Ponów teraz',
                                            en: 'Retry now'))),
                                  ],
                                ]),
                          ),
                        if (_receipt != null)
                          Semantics(
                              key: _statusAnchor,
                              liveRegion: true,
                              child: ListTile(
                                  contentPadding: EdgeInsets.zero,
                                  leading:
                                      const Icon(Icons.check_circle_outline),
                                  title: Text(tr(
                                      pl: 'Zgłoszenie przyjęte',
                                      en: 'Feedback received')),
                                  subtitle: Text(tr(
                                      pl: 'Numer zgłoszenia: $_receipt',
                                      en: 'Reference: $_receipt')))),
                        if (retry == null || _text.text.trim().isNotEmpty)
                          FilledButton.icon(
                              style: FilledButton.styleFrom(
                                  minimumSize: const Size(0, 48)),
                              onPressed: _busy ? null : () => _send(),
                              icon: const Icon(Icons.send_outlined),
                              label: Text(_busy
                                  ? tr(pl: 'Wysyłanie…', en: 'Sending…')
                                  : _photo != null
                                      ? tr(pl:'Sprawdź przed wysłaniem',en:'Review before sending')
                                      : tr(
                                      pl: 'Wyślij prywatnie',
                                      en: 'Send privately'))),
                        ..._queueSection(rejected: false),
                        ..._queueSection(rejected: true),
                      ])))),
    );
    // Protect only unsaved input. Queued reports are already on the device.
    return ValueListenableBuilder<TextEditingValue>(
      valueListenable: _text,
      child: page,
      builder: (context, value, child) => PopScope<Object?>(
        canPop: value.text.trim().isEmpty && _photo == null,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) _confirmExit();
        },
        child: child!,
      ),
    );
  }
}
