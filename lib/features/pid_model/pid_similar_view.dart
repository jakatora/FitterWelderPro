import '../../widgets/workshop_app_bar.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import '../../i18n/app_language.dart';
import 'pid_editor.dart';
import 'pid_info.dart';
import 'pid_location.dart';
import 'pid_reader.dart';
import 'pid_similar_symbols.dart';

typedef PidMatchChoice = ({
  PidSymbolMatch match,
  PipeTrace? existing,
  PidInfo? verified
});

class PidSimilarView extends StatefulWidget {
  const PidSimilarView(
      {super.key,
      required this.drawing,
      required this.seed,
      required this.region,
      required this.parts,
      required this.thumbnail});
  final PidDrawing drawing;
  final PipeTrace seed;
  final Rect region;
  final List<PipeTrace> parts;
  final Widget Function(Rect region, double width, double height) thumbnail;

  @override
  State<PidSimilarView> createState() => _PidSimilarViewState();
}

class _PidSimilarViewState extends State<PidSimilarView> {
  late final matches = compute(findSimilarPidSymbols, (
    widget.drawing.displayImage,
    widget.drawing.width,
    widget.drawing.height,
    widget.region
  ));
  String tr(String pl, String en) => context.tr(pl: pl, en: en);
  bool get polish => context.language == AppLanguage.pl;

  PipeTrace? placed(Rect box) {
    PipeTrace? nearest;
    var best = double.infinity;
    for (final p in widget.parts) {
      if (identical(p, widget.seed) ||
          {
            PidKind.pipe,
            PidKind.instrumentLine,
            PidKind.drawingMark,
            PidKind.flowArrow
          }.contains(p.info.kind)) {
        continue;
      }
      final delta = Offset((p.x1 + p.x2) / 2, (p.y1 + p.y2) / 2) - box.center;
      if (delta.dx.abs() > box.width * .46 || delta.dy.abs() > box.height * .46) {
        continue;
      }
      if (delta.distanceSquared < best) {
        best = delta.distanceSquared;
        nearest = p;
      }
    }
    return nearest;
  }

  Future<void> choose(PidSymbolMatch match, PipeTrace? existing) async {
    PidInfo? verified;
    if (existing == null) {
      final seed = similarPidCandidate(widget.seed, widget.region, match);
      verified = await showDialog<PidInfo>(
          context: context, builder: (_) => PidEditor(seed.info));
      if (!mounted || verified == null) return;
    }
    Navigator.pop<PidMatchChoice>(
        context, (match: match, existing: existing, verified: verified));
  }

  Widget heading() {
    final theme = Theme.of(context).textTheme;
    return Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
        child: Row(children: [
          widget.thumbnail(widget.region, 82, 70),
          const SizedBox(width: 14),
          Expanded(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                Text(tr('Wybrany symbol', 'Selected symbol'),
                    style: theme.labelMedium),
                const SizedBox(height: 4),
                Text(widget.seed.info.label(polish), style: theme.titleMedium),
              ])),
        ]));
  }

  Widget matchRow(int index, PidSymbolMatch match) {
    final theme = Theme.of(context), part = placed(match.region);
    final title = part?.info.label(polish) ??
        tr('Symbol na arkuszu', 'Symbol on drawing');
    final status = part == null
        ? tr('Do rozpoznania', 'To identify')
        : tr('W modelu', 'In the model');
    final action = TextButton.icon(
        key: ValueKey('similar-choose-$index'),
        onPressed: () => choose(match, part),
        icon: Icon(part == null ? Icons.add : Icons.chevron_right, size: 18),
        label: Text(part == null
            ? tr('Rozpoznaj część', 'Identify part')
            : tr('Karta części', 'Part details')));
    return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        child: Row(children: [
          widget.thumbnail(match.region, 88, 76),
          const SizedBox(width: 12),
          Expanded(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                Text(title, style: theme.textTheme.titleSmall),
                Text(status,
                    style: theme.textTheme.bodySmall
                        ?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
                action,
              ])),
          IconButton(
              key: ValueKey('similar-locate-$index'),
              tooltip: tr('Pokaż miejsce na arkuszu', 'Locate on drawing'),
              onPressed: () => showDialog<void>(
                  context: context,
                  builder: (_) => PidPartLocation(
                      drawing: widget.drawing,
                      region: match.region,
                      title: title)),
              icon: const Icon(Icons.my_location)),
        ]));
  }

  Widget message(String text) => Center(
      child: Padding(padding: const EdgeInsets.all(20), child: Text(text)));

  Widget result(
      BuildContext context, AsyncSnapshot<List<PidSymbolMatch>> state) {
    if (state.hasError) {
      return message(tr('Nie udało się porównać symboli na tym zdjęciu.',
          'The symbols could not be compared on this photo.'));
    }
    if (!state.hasData) {
      return Center(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
        const CircularProgressIndicator(),
        const SizedBox(height: 10),
        Text(tr('Porównywanie z arkuszem…', 'Comparing with the drawing…'))
      ]));
    }
    final rows = state.data!;
    if (rows.isEmpty) {
      return message(tr(
          'Na tym arkuszu nie znaleziono drugiego wyraźnie podobnego symbolu.',
          'No other sufficiently similar symbol was found on this drawing.'));
    }
    return ListView.separated(
        itemCount: rows.length + 1,
        separatorBuilder: (_, i) =>
            i == 0 ? const SizedBox.shrink() : const Divider(height: 1),
        itemBuilder: (_, i) {
          if (i > 0) return matchRow(i, rows[i - 1]);
          return Padding(
              padding: const EdgeInsets.fromLTRB(16, 15, 16, 6),
              child: Text(
                  tr('Miejsca do porównania · ${rows.length}',
                      'Locations to compare · ${rows.length}'),
                  style: Theme.of(context).textTheme.titleSmall));
        });
  }

  @override
  Widget build(BuildContext context) {
    final body =
        Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      heading(),
      const Divider(height: 1),
      Expanded(
          child: FutureBuilder<List<PidSymbolMatch>>(
              future: matches, builder: result))
    ]);
    return Dialog.fullscreen(
        child: Scaffold(
            appBar: workshopAppBar(context,
                leading: const CloseButton(),
                title: Text(tr('Podobne symbole', 'Similar symbols'))),
            body: SafeArea(
                child: Center(
                    child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 760),
                        child: body)))));
  }
}
