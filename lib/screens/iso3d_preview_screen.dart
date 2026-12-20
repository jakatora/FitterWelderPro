import 'package:flutter/material.dart';

import '../domain/iso3d/pipe_scene.dart';
import '../i18n/app_language.dart';
import '../widgets/iso3d_preview.dart';
import '../widgets/workshop_app_bar.dart';

class Iso3dPreviewScreen extends StatelessWidget {
  const Iso3dPreviewScreen({super.key, required this.scene});

  final PipeScene scene;

  @override
  Widget build(BuildContext context) {
    String tr(String pl, String en) => context.tr(pl: pl, en: en);
    return Scaffold(
      appBar: workshopAppBar(
        context,
        title: Text(tr('Podgląd 3D rurociągu', '3D pipe preview')),
      ),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
            child: Text(
              scene.frame == PipeSceneFrame.geographic
                  ? tr(
                      'Osie: E/W, N/S, UP/DOWN. Długości z wymiarów ISO, CUT z silnika cięcia.',
                      'Axes: E/W, N/S, UP/DOWN. Lengths from ISO dimensions, CUT from the cut engine.')
                  : tr(
                      'Brak strzałki N — osie I / II / III zeszytu. Dodaj strzałkę N, aby opisać N/S/E/W/UP/DOWN.',
                      'No north arrow — notebook axes I / II / III. Add a north arrow to label N/S/E/W/UP/DOWN.'),
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
          if (scene.warnings.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 4),
              child: Text(
                scene.warnings.join('\n'),
                key: const Key('iso3d-warnings'),
                style: TextStyle(
                  color: Theme.of(context).colorScheme.error,
                  fontSize: 12,
                ),
              ),
            ),
          Expanded(
            child: Iso3dPreview(
              key: const Key('iso3d-preview'),
              scene: scene,
            ),
          ),
        ],
      ),
    );
  }
}
