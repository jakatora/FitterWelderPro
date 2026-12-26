part of 'pid_photo_path_view.dart';

/// Navigation follows the existing trace, never a guessed flow direction.
extension _PipeWalk on _PidPhotoPathViewState {
  Widget _walkMap(int step) {
    final pipe = ordered[step];
    // Keep endpoint numbering identical to the overview, but do not pin
    // distant components to the edge of a cropped view.
    final tips = [
      for (final (i, end) in path.ends.indexed)
        end.last == pipe ? pins[i] : null
    ];
    final page =
        Size(widget.drawing.width.toDouble(), widget.drawing.height.toDouble());
    final crop = PidPhotoPath.bounds([pipe, ...tips.nonNulls], page);
    return PidConnectionMap(
        key: ObjectKey(pipe),
        drawing: widget.drawing,
        turns: widget.turns,
        current: pipe,
        parts: tips,
        strokes: path.strokes,
        emphasized: [pipe],
        arrows: const [],
        originalOnly: originalOnly,
        focusPipe: true,
        frame: crop.inflate(42).intersect(Offset.zero & page),
        go: pick,
        name: describe);
  }

  String _directionFor(PipeTrace pipe, bool conflict) {
    if (conflict) {
      return tr('Strzałki są sprzeczne. Porównaj je przed ustaleniem kierunku.',
          'Arrows disagree. Compare them before deciding the direction.');
    }
    final arrow = pipe.info.flowMark;
    if (arrow == null) {
      return tr('Kierunek nieznany. Poszukaj strzałki na tym odcinku.',
          'Direction unknown. Look for an arrow on this section.');
    }
    if (!arrow.visible) {
      return arrow.source == PidFlowSource.unreadable
          ? tr('Strzałka nieczytelna. Sprawdź oryginał.',
              'Arrow unreadable. Check the original.')
          : tr('Możliwa strzałka. Sprawdź jej grot na oryginale.',
              'Possible arrow. Check its tip on the original.');
    }
    final direction = arrow.direction(
        Offset(pipe.x1, pipe.y1), Offset(pipe.x2, pipe.y2), pl,
        turns: widget.turns);
    return arrow.source == PidFlowSource.user
        ? tr('Wpis użytkownika · $direction', 'User entry · $direction')
        : tr('Strzałka na rysunku · $direction', 'Drawing arrow · $direction');
  }

  String _stopHint(PidPhotoEnd end) {
    if (end.reason case final reason?) {
      final next = switch (reason) {
        PidPathBreak.crossing => tr(
            'Sprawdź w legendzie, jak odróżnić odgałęzienie od skrzyżowania.',
            'Check the legend for the difference between a branch and a crossing.'),
        PidPathBreak.diameter =>
          tr('Porównaj oba oznaczenia DN.', 'Compare the two DN labels.'),
        PidPathBreak.arrows =>
          tr('Porównaj obie strzałki.', 'Compare both arrows.'),
        PidPathBreak.fluid ||
        PidPathBreak.colour =>
          tr('Sprawdź medium w legendzie.', 'Check the fluid in the legend.'),
        _ => tr('Porównaj opisy po obu stronach.',
            'Compare the labels on both sides.'),
      };
      return '${breakDescription(reason)}. $next';
    }
    if (end.junction) {
      return tr('Porównaj odgałęzienia z legendą.',
          'Check the branches against the legend.');
    }
    if (end.component != null) {
      return tr('Sprawdź symbol i przyłącza w karcie elementu.',
          'Check the symbol and ports on the component card.');
    }
    return tr(
        'Tu kończy się odczyt. Poszukaj dalszej linii lub odsyłacza do arkusza.',
        'The trace stops here. Look for a continuation or a sheet reference.');
  }

  Widget _walkPanel(int step, bool conflict) {
    final pipe = ordered[step];
    final info = pipe.info;
    final theme = Theme.of(context);
    final labels = [
      if (info.routeConflict || info.dnOrigin == 'conflict')
        breakDescription(PidPathBreak.conflict)
      else ...[
        if (!info.localRoute &&
            info.route.isNotEmpty &&
            !RegExp(r'^L-\d+$').hasMatch(info.route))
          info.route,
        if (info.dn.isNotEmpty) 'DN ${info.dn}',
        if (info.pipeFluidCode.isNotEmpty)
          '${tr("Kod medium", "Fluid code")} ${info.pipeFluidCode}',
        if (info.needsReview) tr('Do sprawdzenia', 'Unverified'),
      ],
    ];
    final last = ordered.length;
    return SingleChildScrollView(
        key: ValueKey(step),
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 20),
        child:
            Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            if (last > 1)
              IconButton.filledTonal(
                  key: const ValueKey('pid-path-prev'),
                  tooltip: tr('Poprzedni odcinek', 'Previous section'),
                  onPressed: step == 0 ? null : () => walkTo(step - 1),
                  icon: const Icon(Icons.chevron_left)),
            Expanded(
                child: Text(
                    tr('Odcinek ${step + 1} z $last',
                        'Section ${step + 1} of $last'),
                    textAlign: TextAlign.center,
                    style: theme.textTheme.titleMedium)),
            if (last > 1)
              IconButton.filledTonal(
                  key: const ValueKey('pid-path-next'),
                  tooltip: tr('Następny odcinek', 'Next section'),
                  onPressed: step + 1 >= last ? null : () => walkTo(step + 1),
                  icon: const Icon(Icons.chevron_right)),
          ]),
          if (last > 1)
            Text(
                tr('Kolejność kroków nie wskazuje kierunku przepływu.',
                    'Step order does not indicate flow direction.'),
                textAlign: TextAlign.center,
                style: theme.textTheme.bodySmall),
          const SizedBox(height: 10),
          if (labels.isNotEmpty)
            Text(labels.join(' · '), style: theme.textTheme.titleSmall),
          Text(_directionFor(pipe, conflict)),
          if (info.dn.isNotEmpty &&
              info.dnOrigin != 'conflict' &&
              !info.routeConflict)
            Text(
                tr('DN to rozmiar nominalny rury.',
                    'DN is the nominal pipe size.'),
                style: theme.textTheme.bodySmall),
          if (widget.reviewDirection != null) ...[
            const SizedBox(height: 8),
            OutlinedButton.icon(
                key: const ValueKey('pid-path-direction'),
                onPressed: checking ? null : () => checkDirection(pipe),
                icon: const Icon(Icons.zoom_in),
                label: Text(tr('Sprawdź strzałkę', 'Check the arrow'))),
            if (failed)
              Text(
                  tr('Nie zapisano. Otwórz ponownie aktualny arkusz.',
                      'Not saved. Reopen the current sheet.'),
                  style: TextStyle(color: theme.colorScheme.error)),
          ],
          if (path.ends.isEmpty)
            Text(tr('Brak wyznaczonych końców. Sprawdź przebieg na arkuszu.',
                'No endpoints identified. Check the path on the sheet.')),
          for (final (n, end) in path.ends.indexed)
            if (end.last == pipe) ...[
              const Divider(height: 24),
              Text('${n + 1} · ${endName(end)}',
                  style: theme.textTheme.titleMedium),
              const SizedBox(height: 4),
              Text(_stopHint(end)),
              const SizedBox(height: 8),
              FilledButton.tonalIcon(
                  key: ValueKey('pid-walk-stop-$n'),
                  icon: const Icon(Icons.my_location),
                  label: Text(
                      tr('Sprawdź punkt ${n + 1}', 'Check point ${n + 1}')),
                  onPressed: () => selectEnd(n)),
            ],
          if (path.ends.any((e) =>
              e.last == pipe && e.junction &&
              (e.reason == null || e.reason == PidPathBreak.crossing)))
            const PidJunctionLessonButton(),
          if (widget.sourceSheet case final source?)
            PidWalkLegend(
                key: const ValueKey('pid-walk-legend'),
                owner: source.owner,
                projectId: source.id,
                drawing: widget.drawing,
                turns: widget.turns,
                pipe: pipe,
                ends: path.ends),
          if (widget.sourceSheet case final source?
              when PidLineSheets.number(pipe) != null)
            Padding(
                padding: const EdgeInsets.only(top: 10),
                child: OutlinedButton.icon(
                    key: const ValueKey('pid-other-sheets'),
                    icon: const Icon(Icons.find_in_page_outlined),
                    label: Text(tr(
                        'Szukaj na innych arkuszach', 'Find on other sheets')),
                    onPressed: () {
                      if (!source.owner.isCurrent) return;
                      Navigator.push(
                          context,
                          ownerBoundPageRoute<void>(
                              builder: (_) => PidLineSheets(
                                  sourceId: source.id,
                                  owner: source.owner,
                                  pipe: pipe)));
                    })),
        ]));
  }
}
