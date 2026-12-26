import 'package:flutter/material.dart';
import '../database/iso_scan_dao.dart';
import '../domain/iso_notebook/iso_length_text.dart';
import '../domain/iso_notebook/sketch_cut.dart';
import '../i18n/app_language.dart';
import '../utils/decimal_parse.dart';
import '../services/iso_scanner_ai.dart';
import '../services/prefab_engine.dart' show SideStop;
import '../services/scan_outputs.dart';
import '../services/scan_to_project.dart';
import 'iso_scan_archive.dart' show StoredIsoReading;
import 'scan_review_screen.dart' show ScanReviewScreen;

typedef SketchLengthEnd = ({SketchEndKind kind, SideStop stop});
typedef SketchLengthEnds = ({SketchLengthEnd a, SketchLengthEnd b});

SketchLengthEnd _end(ScanEndpoint endpoint, SideStop stop) {
  if (endpoint.isOpenEnd) {
    return (kind: SketchEndKind.free, stop: SideStop.face);
  }
  final kind = endpoint.isAxial
      ? SketchEndKind.axial
      : endpoint.tool == 'flange'
          ? SketchEndKind.flange
          : SketchEndKind.body;
  return (kind: kind, stop: stop);
}

/// Rebuild the saved review exactly as in the scanner. No raw OCR suggestions,
/// partial legs, merged lengths, angle conflicts or stale review snapshots.
List<PlannedSegment> matchingScanLengths(
    IsoScanRecord row, ScanCutDraft draft, SketchLengthEnds target) {
  try {
    if (draft.ref != row.projectRef) return const [];
    final data = draft.inputs;
    if (data == null) return const [];
    final original =
        scanWithSegmentIds(AiScanResult.fromEnvelope(row.envelope!));
    if (original.isError) return const [];
    final edits = ScanReviewScreen.decodeDraft(data, original);
    final current = edits.rebuild();
    final gate = evaluateReview(
        plan: current.plan,
        segments: current.segments,
        materialGroup: edits.material,
        headerComplete: (parseDecimal(edits.diameter) ?? 0) > 0 &&
            (parseDecimal(edits.wall) ?? 0) > 0 &&
            edits.material != null);
    if (!gate.canSaveProject) return const [];
    return gate.savable.where((s) {
      final stops = s.stops;
      final mm = s.isoMm;
      final id = s.sourceParts.singleOrNull;
      if (stops == null ||
          mm == null ||
          mm <= 0 ||
          !mm.isFinite ||
          id == null) {
        return false;
      }
      final raw =
          current.geometry.segments.where((e) => e.id == id).singleOrNull;
      if (raw == null ||
          raw.auxiliary ||
          !raw.userConfirmed ||
          scanDimensionMm(raw) != mm ||
          scanProjectionMismatch(raw)) {
        return false;
      }
      final a = _end(s.start, stops.start), b = _end(s.end, stops.end);
      return (a == target.a && b == target.b) ||
          (a == target.b && b == target.a);
    }).toList();
  } catch (_) {
    // A corrupt or incompatible archive entry cannot supply a length.
    return const [];
  }
}

typedef _Source = ({
  StoredIsoReading reading,
  ScanCutDraft draft,
  List<PlannedSegment> runs
});

class IsoScanLengthPicker extends StatefulWidget {
  const IsoScanLengthPicker(
      {super.key,
      required this.dao,
      required this.ends,
      required this.label,
      required this.previous});
  final IsoScanDao dao;
  final SketchLengthEnds ends;
  final String label, previous;

  @override
  State<IsoScanLengthPicker> createState() => _PickerState();
}

class _PickerState extends State<IsoScanLengthPicker> {
  late final _entries = _load();
  bool _busy = false;
  bool _stale = false;
  String tr(String pl, String en) => context.tr(pl: pl, en: en);

  Future<List<_Source>> _load() async {
    final results = <_Source>[];
    for (final (row, draft) in await widget.dao.listWithReviews()) {
      if (draft == null) continue;
      final runs = matchingScanLengths(row, draft, widget.ends);
      if (runs.isEmpty) continue;
      results.add((
        reading: StoredIsoReading.fromDraft(row, draft),
        draft: draft,
        runs: runs
      ));
    }
    return results;
  }

  Future<void> _select(_Source source, PlannedSegment run) async {
    if (_busy || _stale) return;
    setState(() => _busy = true);
    try {
      final current = await widget.dao.readCuts(source.draft.ref);
      if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
      if (current.sameVersion(source.draft)) {
        Navigator.of(context).pop(run.isoMm);
        return;
      }
    } catch (_) {}
    if (mounted) setState(() => _stale = true);
  }

  String _endpoint(ScanEndpoint e) {
    final name = e.componentId ?? tr('koniec', 'end');
    return switch (e.tool) {
      'elbow45' => '$name (45°)',
      'elbow90' => '$name (90°)',
      _ => name,
    };
  }

  String _name(SketchLengthEnd e) {
    if (e.kind == SketchEndKind.axial && e.stop == SideStop.centre) {
      return tr('oś', 'centre');
    }
    if (e.kind == SketchEndKind.free) return tr('koniec rury', 'pipe end');
    final n = sketchStopWords(e.kind, e.stop);
    return tr(n.pl, n.en);
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;
    final title =
        tr('Wymiar ISO do ${widget.label}', 'ISO length for ${widget.label}');
    return SafeArea(
        child: ConstrainedBox(
            constraints: BoxConstraints(
                maxHeight: MediaQuery.sizeOf(context).height * .83),
            child: FutureBuilder<List<_Source>>(
                future: _entries,
                builder: (context, state) {
                  final entries = state.data ?? const <_Source>[];
                  return ListView(
                      shrinkWrap: true,
                      padding: const EdgeInsets.fromLTRB(18, 10, 18, 24),
                      children: [
                        Row(children: [
                          Expanded(child: Text(title, style: t.titleLarge)),
                          IconButton(
                              onPressed: () => Navigator.pop(context),
                              icon: const Icon(Icons.close),
                              tooltip: tr('Zamknij', 'Close'))
                        ]),
                        Text(
                            '${_name(widget.ends.a)} – ${_name(widget.ends.b)}',
                            style: t.titleSmall?.copyWith(color: cs.primary)),
                        const SizedBox(height: 8),
                        Text(tr(
                            'Wybierz długość. Zeszyt przeliczy cięcie według kształtek i szczeliny na szkicu.',
                            'Choose the drawing length. The notebook calculates the cut with the fittings and gap in this sketch.')),
                        if (entries.isNotEmpty && !_stale && widget.previous.isNotEmpty) ...[
                          const SizedBox(height: 8),
                          Text(
                              tr('Zastąpisz wpis ${widget.previous} mm.',
                                  'Replaces ${widget.previous} mm.'),
                              style: t.labelLarge)
                        ],
                        const SizedBox(height: 12),
                        if (_stale || state.hasError)
                          Text(
                              tr('Nie udało się potwierdzić wersji skanu. Otwórz listę ponownie.',
                                  'Could not verify the scan version. Reopen this list.'),
                              style: TextStyle(color: cs.error))
                        else if (state.connectionState != ConnectionState.done)
                          const LinearProgressIndicator()
                        else if (entries.isEmpty)
                          Text(tr(
                              'Brak zatwierdzonych wymiarów z takimi końcami. W Skanerze ISO sprawdź wymiar i zapisz poprawkę.',
                              'No confirmed lengths match these endpoints. Review the dimension and save the correction in the ISO scanner.'))
                        else
                          for (final entry in entries) ...[
                            const Divider(),
                            Text(
                                [
                                  entry.reading.archiveName,
                                  entry.reading.titleBlock.drawingNumber,
                                  entry.reading.titleBlock.revision,
                                  entry.reading.titleBlock.sheet,
                                  entry.reading.date
                                ]
                                    .whereType<String>()
                                    .where((s) => s.isNotEmpty)
                                    .toSet()
                                    .join(' · '),
                                style: t.labelLarge),
                            for (final run in entry.runs)
                              ListTile(
                                  key: ValueKey(
                                      'iso-from-${entry.reading.record.id}-${run.sourceId}'),
                                  enabled: !_busy,
                                  contentPadding: EdgeInsets.zero,
                                  onTap: () => _select(entry, run),
                                  title: Text(
                                      'ISO ${isoLengthExpression(run.isoMm!)} mm',
                                      style: t.titleMedium?.copyWith(
                                          fontWeight: FontWeight.bold)),
                                  subtitle: Text([
                                    '${run.sourceId} · ${_endpoint(run.start)} – ${_endpoint(run.end)}',
                                    if (run.dn != null) 'DN ${run.dn}'
                                  ].join(' · ')),
                                  trailing: const Icon(Icons.input_rounded)),
                          ]
                      ]);
                })));
  }
}
