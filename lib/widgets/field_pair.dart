import 'package:flutter/material.dart';

/// A pair of fields with a stable element tree while the available width changes.
class FieldPair extends StatelessWidget {
  final Widget left;
  final Widget right;
  final double minColumnWidth;

  const FieldPair({
    super.key,
    required this.left,
    required this.right,
    this.minColumnWidth = 171,
  });

  @override
  Widget build(BuildContext context) => FieldRow(
    minColumnWidth: minColumnWidth,
    children: [left, right],
  );
}

/// Wraps form fields at their readable width, including the user's text scale.
class FieldRow extends StatelessWidget {
  final List<Widget> children;
  final double minColumnWidth;

  const FieldRow({super.key, required this.children, this.minColumnWidth = 171});

  @override
  Widget build(BuildContext context) {
    if (children.isEmpty) return const SizedBox.shrink();
    return LayoutBuilder(builder: (context, constraints) {
      const gap = 10.0;
      final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
      final width = constraints.maxWidth;
      final columns = width.isFinite
          ? ((width + gap) / (minColumnWidth * scale + gap))
              .floor().clamp(1, children.length)
          : children.length;
      final fieldWidth = width.isFinite
          ? (width - gap * (columns - 1)) / columns
          : minColumnWidth * scale;
      // Wrap keeps each control mounted when columns change. Its selection,
      // focus and editing state therefore survive resizing a desktop window.
      return Wrap(
        spacing: gap,
        runSpacing: gap,
        children: [
          for (final field in children) SizedBox(width: fieldWidth, child: field),
        ],
      );
    });
  }
}

