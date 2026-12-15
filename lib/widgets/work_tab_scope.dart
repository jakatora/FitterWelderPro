import 'package:flutter/widgets.dart';

/// The tools dashboard and project list can both change the same records.
/// Their independent Navigator stacks do not receive each other's pop events.
class WorkTabScope extends InheritedWidget {
  const WorkTabScope({super.key, required this.active, required super.child});
  final bool active;

  static bool activeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<WorkTabScope>()?.active ?? true;

  @override
  bool updateShouldNotify(WorkTabScope oldWidget) => oldWidget.active != active;
}
