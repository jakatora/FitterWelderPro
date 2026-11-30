import 'package:flutter/material.dart';
import '../i18n/app_language.dart';

/// Keeps the primary action and editable content usable above the keyboard.
class WorkshopFormDialog extends StatelessWidget {
  final String title;
  final String cancelLabel;
  final String submitLabel;
  final VoidCallback onClose;
  final VoidCallback onSubmit;
  final bool saving;
  final String? error;
  final double maxWidth;
  final Widget child;

  const WorkshopFormDialog({
    super.key,
    required this.title,
    required this.cancelLabel,
    required this.submitLabel,
    required this.onClose,
    required this.onSubmit,
    this.saving = false,
    this.error,
    this.maxWidth = 560,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      clipBehavior: Clip.antiAlias,
      child: SizedBox(
        width: maxWidth,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
              child: LayoutBuilder(builder: (context, constraints) {
                final textScale =
                    MediaQuery.textScalerOf(context).scale(16) / 16;
                final compact = constraints.maxWidth < 440 * textScale;
                final saveAction = saving ? null : onSubmit;
                return Row(
                  children: [
                    IconButton(
                      onPressed: saving ? null : onClose,
                      tooltip: cancelLabel,
                      icon: const Icon(Icons.close),
                    ),
                    const SizedBox(width: 4),
                    Expanded(
                      child: Semantics(
                        header: true,
                        child: Text(title, style: theme.textTheme.titleMedium),
                      ),
                    ),
                    const SizedBox(width: 6),
                    if (compact)
                      IconButton.filled(
                        onPressed: saveAction,
                        tooltip: submitLabel,
                        icon: const Icon(Icons.check),
                      )
                    else
                      ElevatedButton(
                        onPressed: saveAction,
                        child: Text(saving
                            ? context.tr(pl: 'Zapisywanie…', en: 'Saving…')
                            : submitLabel),
                      ),
                  ],
                );
              }),
            ),
            const Divider(height: 1),
            if (error != null)
              Semantics(
                liveRegion: true,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                  child: Text(error!,
                      style: TextStyle(color: theme.colorScheme.error)),
                ),
              ),
            Flexible(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                child: AbsorbPointer(absorbing: saving, child: child),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
