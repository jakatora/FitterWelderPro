import 'package:flutter/material.dart';

import '../domain/iso3d/pipe_scene.dart';
import '../i18n/app_language.dart';
import '../widgets/iso3d_preview.dart';
import '../widgets/account_session_popup.dart';
import '../widgets/workshop_app_bar.dart';

class Iso3dPreviewScreen extends StatelessWidget {
  const Iso3dPreviewScreen(
      {super.key,
      required this.scene,
      this.onDirections,
      this.onReviewCuts,
      this.onReverse,
      this.onEnterGap,
      this.pendingDirections = 0,
      this.pendingOutlets = 0,
      this.actionForReducer,
      this.actionForRun});

  final PipeScene scene;
  final VoidCallback? onDirections;
  final VoidCallback? onReviewCuts;
  final VoidCallback? onReverse;
  final VoidCallback? onEnterGap;
  final int pendingDirections, pendingOutlets;
  final IsoRunAction? actionForRun;
  final IsoRunAction? actionForReducer;

  @override
  Widget build(BuildContext context) {
    String tr(String pl, String en) => context.tr(pl: pl, en: en);
    final issuesCount = scene.warnings.length + (onEnterGap == null ? 0 : 1);
    final gapOnly = onEnterGap != null && scene.warnings.isEmpty;
    VoidCallback? actionAt(int i) {
      if (i == scene.warnings.length) return onEnterGap;
      if (scene.directionWarnings.containsKey(i)) return onDirections;
      final reducer = scene.reducerWarnings[i];
      if (reducer != null) return actionForReducer?.call(reducer);
      final id = scene.dimensionWarnings[i];
      return id == null ? null : actionForRun?.call(id);
    }

    final missingLength = scene.dimensionWarnings.values.any(
        (id) => !scene.runs.any((run) => run.id == id));
    final warningsButton = TextButton.icon(
      key: const Key('iso3d-warnings'),
      icon: const Icon(Icons.warning_amber_rounded),
      style: TextButton.styleFrom(
          foregroundColor: Theme.of(context).colorScheme.error),
      label: Text(gapOnly
          ? tr('Wpisz szczelinę do CUT', 'Enter gap for CUT')
          : missingLength
              ? tr('Brak wymiaru · uwagi ($issuesCount)',
                  'Missing length · issues ($issuesCount)')
              : tr('Do sprawdzenia ($issuesCount)', 'Check issues ($issuesCount)')),
      onPressed: gapOnly ? onEnterGap : () async {
        final selected = await showOwnerBoundBottomSheet<int>(
          context: context,
          showDragHandle: true,
          builder: (ctx) => SafeArea(
              child: ListView.separated(
            shrinkWrap: true,
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
            itemCount: issuesCount,
            itemBuilder: (_, i) {
              if (i == scene.warnings.length) {
                return FilledButton.icon(
                  key: const Key('iso3d-enter-gap'),
                  icon: const Icon(Icons.straighten),
                  label: Text(tr('Wpisz szczelinę do CUT', 'Enter gap for CUT')),
                  onPressed: () => Navigator.pop(ctx, i),
                );
              }
              final reducer = scene.reducerWarnings[i];
              final id = scene.dimensionWarnings[i];
              final description = Text(scene.warnings[i]);
              if (actionAt(i) == null) {
                return description;
              }
              final direction = scene.directionWarnings[i];
              return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    description,
                    const SizedBox(height: 8),
                    if (direction != null)
                      FilledButton.icon(
                        key: ValueKey('iso3d-direction-$direction'),
                        icon: const Icon(Icons.explore_outlined),
                        label: Text(tr('Sprawdź kierunki', 'Check directions')),
                        onPressed: () => Navigator.pop(ctx, i),
                      )
                    else
                      FilledButton.icon(
                        key: ValueKey(reducer != null
                            ? 'iso3d-face-$reducer'
                            : 'iso3d-measure-$id'),
                        icon: const Icon(Icons.straighten),
                        label: Text(reducer != null
                            ? tr('Wybierz czoło $reducer',
                                'Select face of $reducer')
                            : scene.runs.any((run) => run.id == id)
                                ? tr('Sprawdź wymiar', 'Check dimension')
                                : tr('Uzupełnij wymiar', 'Enter dimension')),
                        onPressed: () => Navigator.pop(ctx, i),
                      ),
                  ]);
            },
            separatorBuilder: (_, i) => const Divider(height: 24),
          )),
        );
        if (selected != null &&
            context.mounted &&
            ModalRoute.of(context)?.isCurrent == true) {
          actionAt(selected)?.call();
        }
      },
    );
    final uncertain = pendingDirections > 0;
    final outlets = pendingOutlets > 0 && onDirections != null;
    final directionTitle = uncertain
        ? tr('Sprawdź kierunki ($pendingDirections)',
            'Check directions ($pendingDirections)')
        : outlets
            ? tr('Rura czy wylot? ($pendingOutlets)',
                'Pipe or open port? ($pendingOutlets)')
            : onReverse == null && onReviewCuts == null
                ? tr('Sprawdź kierunki z rysunkiem',
                    'Check directions against drawing')
                : tr('Kierunki', 'Directions');
    final canFlip = scene.canReverseRoute && onReverse != null;
    final reverseTitle = canFlip
        ? tr('Czytaj od ${scene.runs.last.label}',
            'Read from ${scene.runs.last.label}')
        : '';
    final dirIcon =
        Icon(uncertain ? Icons.explore_off_outlined : Icons.explore_outlined);
    final scheme = Theme.of(context).colorScheme;
    Widget controls({bool withWarnings = false}) {
      final issues = withWarnings && issuesCount > 0;
      return Row(children: [
        if (issues) Flexible(child: warningsButton),
        if (onDirections != null || uncertain)
          if (issues)
            IconButton(
              key: const Key('iso3d-directions'),
              tooltip: directionTitle,
              onPressed: onDirections,
              color: uncertain ? scheme.error : null,
              icon: Badge(
                  label: uncertain ? Text('$pendingDirections') : null,
                  isLabelVisible: uncertain,
                  child: dirIcon),
            )
          else
            Flexible(
                child: TextButton.icon(
              key: const Key('iso3d-directions'),
              onPressed: onDirections,
              style: uncertain
                  ? TextButton.styleFrom(
                      foregroundColor: scheme.onErrorContainer,
                      backgroundColor: scheme.errorContainer)
                  : null,
              icon: dirIcon,
              label: Text(directionTitle),
            )),
        if (onReviewCuts != null)
          Flexible(
            child: FilledButton.tonalIcon(
              key: const Key('iso3d-review-cuts'),
              onPressed: onReviewCuts,
              style: FilledButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8)),
              icon: const Icon(Icons.content_cut, size: 18),
              label: Text(tr('Sprawdź cięcia', 'Review cuts')),
            ),
          ),
        if (canFlip)
          if (issues)
            IconButton(
              key: const Key('iso3d-reverse'),
              icon: const Icon(Icons.swap_horiz),
              tooltip: reverseTitle,
              onPressed: onReverse,
            )
          else
            Flexible(
                child: TextButton.icon(
              key: const Key('iso3d-reverse'),
              icon: const Icon(Icons.swap_horiz),
              onPressed: onReverse,
              label: Text(reverseTitle),
            )),
      ]);
    }

    return Scaffold(
      appBar: workshopAppBar(
        context,
        title: Text(tr('Podgląd 3D rurociągu', '3D pipe preview')),
      ),
      body: SafeArea(child: LayoutBuilder(builder: (context, bounds) {
        final compact = bounds.maxHeight < 420 ||
            (bounds.maxHeight < 540 &&
                MediaQuery.textScalerOf(context).scale(14) > 18);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (compact &&
                (issuesCount > 0 ||
                    onDirections != null || onReviewCuts != null ||
                    canFlip ||
                    uncertain))
              controls(withWarnings: true),
            if (!compact) ...[
              ConstrainedBox(
                constraints: BoxConstraints(maxHeight: bounds.maxHeight * .25),
                child: SingleChildScrollView(
                    child: Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                  child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (issuesCount > 0) warningsButton,
                        Text(
                            scene.isEmpty
                                ? tr(
                                    'Do podglądu potrzebny jest wymiar i kierunek odcinka.',
                                    'A pipe length and direction are needed for a preview.')
                                : uncertain
                                    ? canFlip
                                        ? tr(
                                            'Czytasz od odcinka ${scene.runs.first.label}. Porównaj kierunki ze strzałką N na rysunku.',
                                            'Reading from run ${scene.runs.first.label}. Check directions against the north arrow on the sheet.')
                                        : tr(
                                            'Skan nie potwierdza kierunków. Porównaj trasę ze strzałką N na rysunku.',
                                            'The scan could not verify directions. Compare the route with the north arrow on the drawing.')
                                    : canFlip
                                        ? tr(
                                            'Czytasz od odcinka ${scene.runs.first.label}. Zmiana strony zachowuje numery i długości cięć.',
                                            'Reading from run ${scene.runs.first.label}. Switching ends keeps the run numbers and cut lengths.')
                                        : scene.frame ==
                                                PipeSceneFrame.geographic
                                            ? tr(
                                                'Dotknij etykiety, by przybliżyć rurę. Dotknij rury lub armatury, by zobaczyć szczegóły.',
                                                'Tap a label to zoom in. Tap a pipe or fitting for details.')
                                            : tr(
                                                'Osie I, II, III. Aby zobaczyć kierunki świata, zaznacz północ w zeszycie.',
                                                'Axes I, II, III. Mark north in the notebook for compass directions.'),
                            style: Theme.of(context).textTheme.bodySmall),
                      ]),
                )),
              ),
              if (onDirections != null || onReviewCuts != null || canFlip || uncertain) controls(),
            ],
            Expanded(
                child: Iso3dPreview(
                    key: const Key('iso3d-preview'),
                    scene: scene,
                    isoOnly: onReviewCuts != null,
                    actionForRun: actionForRun)),
          ],
        );
      })),
    );
  }
}
