import 'package:flutter/material.dart';

/// Keeps related inputs and results together on a wide workspace while
/// giving a phone the full available width. Scrolling belongs to the child.
class WorkspaceBody extends StatelessWidget {
  const WorkspaceBody({super.key, required this.child, this.maxWidth = 840});

  final Widget child;
  final double maxWidth;

  @override
  Widget build(BuildContext context) => Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: maxWidth),
          child: SizedBox(width: double.infinity, child: child),
        ),
      );
}
