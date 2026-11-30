import 'package:flutter/material.dart';
import '../../i18n/app_language.dart';

/// Display-only adjustment. OCR, stored evidence and selection coordinates use the original.
Widget pidPhotoContrast(Widget photo, bool enabled) {
  if (!enabled) return photo;
  return ColorFiltered(
    colorFilter: const ColorFilter.matrix([
      1.45,
      0,
      0,
      0,
      -57,
      0,
      1.45,
      0,
      0,
      -57,
      0,
      0,
      1.45,
      0,
      -57,
      0,
      0,
      0,
      1,
      0,
    ]),
    child: photo,
  );
}

class PidContrastButton extends StatelessWidget {
  const PidContrastButton({super.key, required this.enabled, required this.toggle});
  final bool enabled;
  final VoidCallback toggle;
  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4),
        child: Tooltip(
            message: enabled
                ? context.tr(pl: 'Pokaż oryginał', en: 'Show original')
                : context.tr(pl: 'Wzmocnij kontrast', en: 'Increase contrast'),
            child: Semantics(
                toggled: enabled,
                child: TextButton(
                    style: enabled
                        ? TextButton.styleFrom(
                            backgroundColor: colors.primaryContainer,
                            foregroundColor: colors.onPrimaryContainer)
                        : null,
                    onPressed: toggle,
                    child: Text(enabled
                        ? context.tr(pl: 'Oryginał', en: 'Original')
                        : context.tr(pl: 'Kontrast', en: 'Contrast'))))));
  }
}
