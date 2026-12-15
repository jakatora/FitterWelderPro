import 'package:flutter/material.dart';
import '../i18n/app_language.dart';
import 'workshop_calculation.dart';

/// The view can hide completed checks. The record and assessment always
/// include the entire checklist, including previously reported defects.
class InspectionFilter extends StatelessWidget {
  const InspectionFilter(
      {super.key,
      required this.total,
      required this.pending,
      required this.selected,
      required this.onChanged});
  final int total;
  final int pending;
  final bool selected;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final label = context.tr(
        pl: 'Do sprawdzenia ($pending)', en: 'Needs attention ($pending)');
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        LinearProgressIndicator(
          value: total == 0 ? 0 : 1 - pending / total,
          color: context.calcArc,
          backgroundColor: context.calcBorder,
          semanticsLabel: label,
        ),
        const SizedBox(height: 4),
        Align(
            alignment: AlignmentDirectional.centerStart,
            child: FilterChip(
              label: Text(label, softWrap: true),
              materialTapTargetSize: MaterialTapTargetSize.padded,
              selected: selected,
              onSelected: onChanged,
            )),
        if (selected && pending == 0)
          Text(
              context.tr(
                  pl: 'Brak pozostałych pozycji. Wyłącz filtr, aby sprawdzić wpisy.',
                  en: 'No remaining items. Turn off the filter to review all entries.'),
              style: TextStyle(color: context.calcTextSec)),
      ]),
    );
  }
}
