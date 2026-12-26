import 'package:flutter/material.dart';
import '../domain/iso_notebook/iso_length_text.dart';
import '../i18n/app_language.dart';
import '../services/iso_scanner_ai.dart';
import '../services/iso_dimension_locations.dart';
import '../services/scan_geometry.dart';
import '../services/scan_to_project.dart' show scanOffsetConflicts;
import 'number_field.dart';
import 'scan_photo_comparison.dart';

/// The signs here are always from the source run's start to its end, even
/// when the fitter is exploring the 3D view in the reverse direction.
class ScanOffsetDialog extends StatefulWidget {
  final AiSegment run;
  final AiScanResult? geometry;
  final IsoOffsetHint? hint;
  final ValueChanged<Map<String, double>>? onSave;
  final double? previousMm;
  final ImageProvider? preview;
  final int turns;
  final ValueChanged<int>? onRotate;
  const ScanOffsetDialog(
      {super.key,
      required this.run,
      this.geometry,
      this.hint,
      this.onSave,
      this.previousMm,
      this.preview,
      this.turns = 0,
      this.onRotate});
  @override
  State<ScanOffsetDialog> createState() => _ScanOffsetState();
}

class _ScanOffsetState extends State<ScanOffsetDialog> {
  static const _pairs = [
    ['E', 'W'],
    ['N', 'S'],
    ['UP', 'DOWN']
  ];
  final _axes = ['', '', ''];
  final _fields = List.generate(3, (_) => TextEditingController());
  final _duplicate = <int>{};
  IsoOffsetHint? _hint;
  int? _locatedLeg;

  @override
  void initState() {
    super.initState();
    final s = widget.run;
    final Map<String, double?> legs =
        s.partialProjections.isNotEmpty ? s.partialProjections : s.projections;
    for (final entry in legs.entries) {
      final axis = axisVector(entry.key);
      if (axis == null) continue;
      final i = axis.x != 0
          ? 0
          : axis.y != 0
              ? 1
              : 2;
      if (_axes[i].isNotEmpty) {
        _duplicate.add(i);
        _fields[i].clear();
        continue;
      }
      final n = entry.value;
      final sign = [axis.x, axis.y, axis.z][i] * ((n ?? 0) < 0 ? -1 : 1);
      _axes[i] = _pairs[i][sign < 0 ? 1 : 0];
      if (n != null && n.isFinite && n != 0) {
        _fields[i].text = isoLengthExpression(n.abs());
      } else if (n == null && widget.hint != null && widget.preview != null) {
        _hint = widget.hint;
        _locatedLeg = i;
        _fields[i].text = isoLengthExpression(_hint!.trace.mm);
      }
    }
    for (final i in _duplicate) {
      _axes[i] = '';
    }
  }

  @override
  void dispose() {
    for (final f in _fields) {
      f.dispose();
    }
    super.dispose();
  }

  String tr(String pl, String en) => context.tr(pl: pl, en: en);

  String _name(String axis) => switch (axis) {
        'E' => tr('E · Wschód', 'E · East'),
        'W' => tr('W · Zachód', 'W · West'),
        'N' => tr('N · Północ', 'N · North'),
        'S' => tr('S · Południe', 'S · South'),
        'UP' => tr('Góra', 'Up'),
        'DOWN' => tr('Dół', 'Down'),
        _ => tr('Pomiń', 'Skip')
      };

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;
    final legs = <String, double>{};
    final missing = <String>[];
    for (int i = 0; i < 3; i++) {
      final axis = _axes[i];
      if (axis.isEmpty) continue;
      final n = parseDecimal(_fields[i].text);
      if (n == null || n <= 0) {
        missing.add(_name(axis));
      } else {
        legs[axis] = n;
      }
    }
    final mm =
        missing.isEmpty && _duplicate.isEmpty ? skewLengthMm(legs) : null;
    final conflicts = <String, List<String>>{};
    if (mm != null && widget.geometry != null) {
      final checks = scanOffsetConflicts(widget.geometry!, widget.run, legs);
      for (final entry in checks.entries) {
        final angle = entry.value.bend.toStringAsFixed(1);
        final expected = isoLengthExpression(entry.value.expected);
        final text = tr('${angle.replaceAll(".", ",")}° zamiast $expected°',
            '$angle° instead of $expected°');
        (conflicts[text] ??= []).add(entry.key);
      }
    }
    final warning = Container(
        key: const Key('offset-angle-warning'),
        margin: const EdgeInsets.only(bottom: 4),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
            color: cs.errorContainer, borderRadius: BorderRadius.circular(10)),
        child: Row(children: [
          Icon(Icons.warning_amber_rounded,
              color: cs.onErrorContainer, size: 19),
          const SizedBox(width: 8),
          Expanded(
              child: Text(
                  [
                    for (final e in conflicts.entries)
                      '${e.value.join(", ")} · ${e.key}',
                    tr('Sprawdź rzuty i kolana.',
                        'Check projections and elbows.'),
                  ].join('\n'),
                  style: t.bodySmall?.copyWith(
                      color: cs.onErrorContainer, fontWeight: FontWeight.w600)))
        ]));
    final previous = widget.previousMm;
    final s = widget.run;
    final from = s.fromId ?? tr('początek', 'start'),
        to = s.toId ?? tr('koniec', 'end');
    final title = conflicts.isNotEmpty && mm != null
        ? tr('Rzuty etażu · ${isoLengthExpression(mm)} mm',
            'Offset projections · ${isoLengthExpression(mm)} mm')
        : tr('Rzuty etażu', 'Offset projections');
    final compact = widget.preview != null &&
        (MediaQuery.sizeOf(context).height < 680 ||
            MediaQuery.viewInsetsOf(context).bottom > 0);
    final keyboard =
        widget.preview != null && MediaQuery.viewInsetsOf(context).bottom > 0;
    final fields = SizedBox(
        width: 420,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (widget.preview == null)
              Text(tr('Od $from do $to', 'From $from to $to'),
                  style: t.titleSmall),
            SizedBox(height: compact ? 0 : 6),
            if (_hint == null || !compact)
              Text(_hint != null
                  ? tr('Sprawdź zaznaczony wymiar i kierunek przed zapisem.',
                      'Check the highlighted dimension and direction before saving.')
                  : compact
                      ? tr('Pomiń tylko osie bez przesunięcia.',
                          'Skip only axes with no travel.')
                      : tr(
                          'Wybierz kierunki i wpisz wymiary z rysunku w mm. Pomiń tylko oś, po której rura się nie przesuwa.',
                          'Choose directions and enter dimensions in mm. Skip an axis only if the pipe has no travel along it.')),
            for (int i = 0; i < 3; i++)
              Padding(
                padding: EdgeInsets.only(top: compact ? 9 : 12),
                child: Row(children: [
                  Expanded(
                      flex: 6,
                      child: DropdownButtonFormField<String>(
                        key: ValueKey('offset-axis-$i'),
                        initialValue: _axes[i],
                        isExpanded: true,
                        decoration: InputDecoration(
                            isDense: true,
                            border: const OutlineInputBorder(),
                            labelText: [
                              tr('Wschód / zachód', 'East / west'),
                              tr('Północ / południe', 'North / south'),
                              tr('Pion', 'Vertical')
                            ][i],
                            contentPadding: EdgeInsets.symmetric(
                                horizontal: 9, vertical: compact ? 10 : 14)),
                        items: [
                          for (final k in ['', ..._pairs[i]])
                            DropdownMenuItem(
                                value: k,
                                child: Text(_name(k),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis))
                        ],
                        onChanged: (v) => setState(() {
                          _axes[i] = v ?? '';
                          _duplicate.remove(i);
                        }),
                      )),
                  const SizedBox(width: 10),
                  Expanded(
                      flex: 5,
                      child: TextField(
                        key: ValueKey('offset-leg-$i'),
                        controller: _fields[i],
                        enabled: _axes[i].isNotEmpty,
                        keyboardType: numberKeyboard(),
                        inputFormatters: numberInputFormatters(),
                        onChanged: (_) => setState(() {}),
                        decoration: InputDecoration(
                            isDense: true,
                            border: const OutlineInputBorder(),
                            labelText: i == _locatedLeg &&
                                    parseDecimal(_fields[i].text) ==
                                        _hint?.trace.mm
                                ? tr('Ze zdjęcia', 'From photo')
                                : null,
                            suffixText: 'mm',
                            hintText:
                                _axes[i].isEmpty ? '—' : tr('Wpisz', 'Enter'),
                            contentPadding: EdgeInsets.symmetric(
                                horizontal: 9, vertical: compact ? 11 : 15)),
                      )),
                ]),
              ),
            SizedBox(height: keyboard ? 6 : 12),
            Container(
              padding: EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: keyboard
                      ? 3
                      : compact
                          ? 6
                          : 12),
              decoration: BoxDecoration(
                  color: mm == null
                      ? cs.surfaceContainerHighest
                      : cs.primaryContainer,
                  borderRadius: BorderRadius.circular(12)),
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (_duplicate.isNotEmpty)
                      Text(tr('Sprzeczne kierunki. Sprawdź osie na rysunku.',
                          'Conflicting directions. Check the axes on the drawing.'))
                    else if (missing.isNotEmpty)
                      Text(tr('Brakuje wymiaru · ${missing.join(", ")}',
                          'Complete ${missing.join(", ")}'))
                    else if (mm == null)
                      Text(tr(
                          'Do obliczenia skosu potrzebne są co najmniej dwa rzuty.',
                          'At least two projections are required.'))
                    else ...[
                      Text(
                          tr('Długość ISO · ${isoLengthExpression(mm)} mm',
                              'ISO length · ${isoLengthExpression(mm)} mm'),
                          style: t.titleMedium?.copyWith(
                              color: cs.onPrimaryContainer,
                              fontWeight: FontWeight.bold)),
                      if (!compact)
                        Text(skewFormula(legs),
                            style: t.bodyMedium
                                ?.copyWith(color: cs.onPrimaryContainer)),
                      if (previous != null &&
                          previous.isFinite &&
                          previous > 0 &&
                          (previous - mm).abs() > .05)
                        Text(
                            tr('Poprzedni wymiar ${isoLengthExpression(previous)} mm zostanie zastąpiony.',
                                'Replaces the previous length of ${isoLengthExpression(previous)} mm.'),
                            style: t.bodyMedium
                                ?.copyWith(color: cs.onPrimaryContainer)),
                    ],
                  ]),
            ),
          ],
        ));
    final cancel = TextButton(
        onPressed: () => Navigator.pop(context),
        child: Text(tr('Anuluj', 'Cancel')));
    final save = FilledButton(
        key: const Key('offset-confirm'),
        onPressed: mm == null
            ? null
            : () {
                if (widget.onSave case final save?) {
                  save(legs);
                } else {
                  Navigator.pop(context, legs);
                }
              },
        child:
            Text(tr('Zapisz długość i kierunek', 'Save length and direction')));
    if (widget.preview != null) {
      return ScanPhotoComparison(
        preview: widget.preview,
        title: title,
        routeEnds: (from, to),
        initialTurns: widget.turns,
        onPreviewTurn: widget.onRotate,
        dimensionEditor: true,
        projection: _hint,
        trace: _hint?.trace,
        dimensions: [if (_hint != null) _hint!.box],
        targetMm: _locatedLeg == null
            ? null
            : parseDecimal(_fields[_locatedLeg!].text),
        fields: fields,
        actions: [
          if (conflicts.isNotEmpty) warning,
          Row(children: [
            cancel,
            const SizedBox(width: 6),
            Expanded(child: save)
          ])
        ],
      );
    }
    return AlertDialog(
      scrollable: true,
      insetPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      titlePadding: const EdgeInsets.fromLTRB(18, 16, 18, 4),
      contentPadding: const EdgeInsets.fromLTRB(18, 8, 18, 6),
      actionsPadding: const EdgeInsets.fromLTRB(12, 4, 12, 10),
      title: Text(title, style: t.titleLarge),
      content: conflicts.isEmpty
          ? fields
          : Column(mainAxisSize: MainAxisSize.min, children: [fields, warning]),
      actions: [cancel, save],
    );
  }
}
