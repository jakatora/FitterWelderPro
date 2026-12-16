import 'package:flutter/material.dart';
import '../../i18n/app_language.dart';
import 'pid_pipe_flow_mark.dart';

/// Choices follow the rotated image. The persisted flag stays relative to the
/// original pipe endpoints, never to the screen or the order of the A/B pins.
class PidArrowReview extends StatefulWidget {
  const PidArrowReview(
      {super.key,
      required this.original,
      this.atEdge = false,
      required this.delta,
      required this.save});
  final PidPipeFlowMark original;
  final Offset delta;
  final bool atEdge;
  final Future<bool> Function(PidPipeFlowMark) save;

  @override
  State<PidArrowReview> createState() => _PidArrowReviewState();
}

enum _Choice { forward, backward, unreadable }

class _PidArrowReviewState extends State<PidArrowReview> {
  _Choice? choice;
  bool busy = false, failed = false;

  Future<void> commit() async {
    final pick = choice;
    if (busy || pick == null) return;
    setState(() {
      busy = true;
      failed = false;
    });
    final old = widget.original;
    final unknown = pick == _Choice.unreadable;
    final mark = PidPipeFlowMark(
        old.fraction,
        unknown ? old.forward : pick == _Choice.forward,
        unknown ? PidFlowSource.unreadable : PidFlowSource.user,
        evidence: old.evidence);
    bool ok;
    try {
      ok = await widget.save(mark);
    } catch (_) {
      ok = false;
    }
    if (!mounted || ModalRoute.isCurrentOf(context) == false) return;
    if (ok) {
      Navigator.pop(context);
    } else {
      setState(() {
        busy = false;
        failed = true;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    String tr(String pl, String en) => context.tr(pl: pl, en: en);
    String action() {
      if (busy) return tr('Zapisywanie…', 'Saving…');
      final selected = choice;
      if (selected == null) return tr('Zapisz na odcinku', 'Save on this pipe');
      if (selected == _Choice.unreadable) {
        return tr('Zapisz bez kierunku', 'Save as unknown');
      }
      final label = PidPipeFlowMark(
              .5, selected == _Choice.forward, PidFlowSource.user)
          .direction(
              Offset.zero, widget.delta, context.language == AppLanguage.pl);
      return '${tr('Zapisz', 'Save')} · $label';
    }

    Widget option(_Choice item) {
      final unknown = item == _Choice.unreadable;
      final arrow =
          PidPipeFlowMark(.5, item == _Choice.forward, PidFlowSource.user);
      final dir = arrow.direction(
          Offset.zero, widget.delta, context.language == AppLanguage.pl);
      return ChoiceChip(
          key: ValueKey('pid-flow-${item.name}'),
          showCheckmark: false,
          avatar: unknown
              ? const Icon(Icons.help_outline, size: 18)
              : Transform.rotate(
                  angle: arrow.axis(Offset.zero, widget.delta).direction,
                  child: const Icon(Icons.arrow_forward, size: 18)),
          label: Text(unknown ? tr('Nieczytelna', 'Unreadable') : dir),
          selected: choice == item,
          onSelected: busy
              ? null
              : (_) => setState(() {
                    choice = item;
                    failed = false;
                  }));
    }

    return SafeArea(
        top: false,
        child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 10),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              if (widget.atEdge)
                Text(
                  tr('Przy brzegu zdjęcia. Nie widać grotu? Wybierz „Nieczytelna”.',
                      'At the photo edge. Can’t see the tip? Choose “Unreadable”.'),
                  key: const Key('pid-flow-edge'),
                  textAlign: TextAlign.center,
                  style: theme.textTheme.titleSmall,
                )
              else
                Text(tr('Co widać na zdjęciu?', 'What does the photo show?'),
                    style: theme.textTheme.titleSmall),
              const SizedBox(height: 4),
              Wrap(spacing: 8, alignment: WrapAlignment.center, children: [
                for (final item in _Choice.values) option(item),
              ]),
              const SizedBox(height: 4),
              if (failed)
                Text(
                    tr('Nie zapisano. Otwórz arkusz ponownie i sprawdź oznaczenie.',
                        'Not saved. Reopen the sheet and check the mark.'),
                    key: const Key('pid-flow-failed'),
                    style: theme.textTheme.bodyMedium
                        ?.copyWith(color: theme.colorScheme.error)),
              FilledButton(
                  key: const Key('pid-flow-commit'),
                  onPressed: busy || choice == null ? null : commit,
                  child: Text(action(), textAlign: TextAlign.center)),
            ])));
  }
}
