import 'package:flutter/material.dart';

/// Keeps the complete caption and help visible with enlarged text on a phone.
/// At normal sizes the control retains its native floating Material label.
class FieldCaption extends StatelessWidget {
  final String? label;
  final String? helper;
  final TextStyle? helperStyle;
  final Widget Function(String? label, String? helper) builder;

  const FieldCaption(
      {super.key,
      required this.label,
      this.helper,
      this.helperStyle,
      required this.builder});

  static bool expandedFor(BuildContext context) =>
      MediaQuery.textScalerOf(context).scale(14) >= 1.3 * 14 &&
      MediaQuery.sizeOf(context).width < 720;

  @override
  Widget build(BuildContext context) {
    final expanded = expandedFor(context);
    final caption = label;
    if (caption == null || caption.isEmpty) return builder(label, helper);
    final theme = Theme.of(context);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (expanded)
          Padding(
            padding: const EdgeInsets.only(bottom: 5),
            child: ExcludeSemantics(
              child: Text(caption,
                  style: theme.textTheme.labelLarge
                      ?.copyWith(color: theme.colorScheme.onSurface)),
            ),
          ),
        Semantics(
          key: const ValueKey('control'),
          container: true,
          label: expanded ? caption : null,
          child: builder(expanded ? null : caption, expanded ? null : helper),
        ),
        if (expanded && helper != null && helper!.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 5),
            child: Text(helper!,
                style: theme.textTheme.bodySmall
                    ?.copyWith(color: theme.colorScheme.onSurfaceVariant)
                    .merge(helperStyle)),
          ),
      ],
    );
  }
}
