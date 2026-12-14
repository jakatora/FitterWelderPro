import 'package:flutter/material.dart';

import '../i18n/app_language.dart';
import '../utils/clipboard_helper.dart';

/// Reference columns keep the same colour family on both surfaces.
({Color text, Color muted, Color orange, Color blue, Color green})
    fitterTableColors(BuildContext context) {
  final scheme = Theme.of(context).colorScheme;
  final dark = scheme.brightness == Brightness.dark;
  return (
    text: scheme.onSurface,
    muted: scheme.onSurfaceVariant,
    orange: dark ? const Color(0xFFFF8E1E) : const Color(0xFF8A4200),
    blue: dark ? const Color(0xFF4A9EFF) : const Color(0xFF145B9C),
    green: dark ? const Color(0xFF2ECC71) : const Color(0xFF146840),
  );
}

/// Expands a dense reference-table row into named readings with their units.
Future<void> showFitterSizeSheet(
  BuildContext context, {
  required String title,
  required String subtitle,
  required List<(String label, String? value)> readings,
  String? note,
}) =>
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      constraints: const BoxConstraints(maxWidth: 560),
      builder: (sheetContext) {
        final theme = Theme.of(sheetContext);
        final missing = context.tr(pl: 'Brak w tabeli', en: 'Not listed');
        final summary = [
          title,
          subtitle,
          for (final (label, value) in readings) '$label: ${value ?? missing}',
          if (note != null) note,
        ].join('\n');
        return SafeArea(
          top: false,
          child: ConstrainedBox(
            constraints: BoxConstraints(
                maxHeight: MediaQuery.sizeOf(sheetContext).height * .88),
            child: ListView(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
              shrinkWrap: true,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                        child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(title, style: theme.textTheme.titleLarge),
                        const SizedBox(height: 4),
                        Text(subtitle, style: theme.textTheme.bodyMedium),
                      ],
                    )),
                    IconButton(
                      tooltip: MaterialLocalizations.of(sheetContext)
                          .closeButtonTooltip,
                      onPressed: () => Navigator.pop(sheetContext),
                      icon: const Icon(Icons.close),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                for (final (label, value) in readings) ...[
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 9),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.baseline,
                      textBaseline: TextBaseline.alphabetic,
                      children: [
                        Expanded(
                            child:
                                Text(label, style: theme.textTheme.bodyMedium)),
                        const SizedBox(width: 12),
                        Expanded(
                            child: Text(value ?? missing,
                                textAlign: TextAlign.end,
                                style: theme.textTheme.titleMedium?.copyWith(
                                  color: value == null
                                      ? theme.colorScheme.onSurfaceVariant
                                      : theme.colorScheme.primary,
                                  fontFeatures: const [
                                    FontFeature.tabularFigures()
                                  ],
                                ))),
                      ],
                    ),
                  ),
                  const Divider(),
                ],
                if (note != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: Text(note, style: theme.textTheme.bodySmall),
                  ),
                const SizedBox(height: 16),
                FilledButton.tonalIcon(
                  onPressed: () => copyToClipboard(context, summary,
                      confirmationLabel: context.tr(
                          pl: 'Skopiowano zestawienie', en: 'Readings copied')),
                  icon: const Icon(Icons.copy_all_outlined),
                  label: Text(context.tr(
                      pl: 'Kopiuj zestawienie', en: 'Copy readings')),
                ),
              ],
            ),
          ),
        );
      },
    );

class FitterTableHint extends StatelessWidget {
  const FitterTableHint({super.key});

  @override
  Widget build(BuildContext context) {
    final color = Theme.of(context).colorScheme.onSurfaceVariant;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 3, 16, 5),
      child: Row(
        children: [
          Icon(Icons.touch_app_outlined, size: 15, color: color),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              context.tr(
                  pl: 'Dotknij wiersza, aby zobaczyć wymiary',
                  en: 'Tap a row to see its dimensions'),
              style:
                  Theme.of(context).textTheme.bodySmall?.copyWith(color: color),
            ),
          ),
        ],
      ),
    );
  }
}

/// Table cell long-press gestures can still copy an individual measurement.
class FitterSizeRow extends StatelessWidget {
  const FitterSizeRow({
    super.key,
    required this.semanticLabel,
    required this.onTap,
    required this.child,
    required this.padding,
    required this.margin,
  });

  final VoidCallback onTap;
  final String semanticLabel;
  final Widget child;
  final EdgeInsets padding, margin;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: margin,
      child: Material(
        color: theme.cardTheme.color ?? theme.colorScheme.surfaceContainerLow,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(10),
          side: BorderSide(color: theme.dividerColor),
        ),
        clipBehavior: Clip.antiAlias,
        child: Semantics(
          button: true,
          label: semanticLabel,
          child: InkWell(
            onTap: onTap,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: kMinInteractiveDimension),
              child: Padding(padding: padding, child: child),
            ),
          ),
        ),
      ),
    );
  }
}
