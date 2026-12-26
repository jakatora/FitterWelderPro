import 'dart:io';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import '../database/iso_scan_dao.dart';
import '../i18n/app_language.dart';
import '../models/project.dart';
import '../screens/iso_scan_archive.dart' show StoredIsoReading;
import '../models/segment.dart';
import '../services/heat_photo_storage.dart';
import '../services/bar_nesting.dart' show formatCutMm;
import '../services/cut_list_summary.dart' show segmentLabel;
import '../utils/decimal_input_text.dart';
import '../services/iso_scanner_ai.dart';
import '../services/local_iso_cut_origin.dart';
import '../services/local_iso_dimensions.dart';
import 'account_session_popup.dart';
import 'iso_reference_photo.dart';
import 'local_record_scope.dart';
import 'scan_photo_comparison.dart';

/// Review the current project against its archived source without another scan.
class CutIsoSource extends StatefulWidget {
  const CutIsoSource(
      {super.key,
      required this.project,
      required this.segments,
      required this.session});
  final Project project;
  final List<Segment> segments;
  final LocalRecordSession session;

  @override
  State<CutIsoSource> createState() => _CutIsoSourceState();
}

class _CutIsoSourceState extends State<CutIsoSource> {
  bool busy = false;

  Future<void> open() async {
    if (busy) return;
    final session = widget.session;
    final project = widget.project;
    final segments = widget.segments;
    final ref = project.scanRef;
    if (ref == null || !session.isCurrent || segments.isEmpty) return;
    final scans = IsoScanDao(captureOwner: session.captureOwner);
    bool active() =>
        mounted &&
        session.isCurrent &&
        identical(project, widget.project) &&
        ModalRoute.isCurrentOf(context) != false;
    void message(String pl, String en) {
      if (!active()) return;
      ScaffoldMessenger.of(context)
        ..clearSnackBars()
        ..showSnackBar(SnackBar(content: Text(context.tr(pl: pl, en: en))));
    }

    void unavailable() => message(
        'Brak odczytu w archiwum lub zmienił się arkusz. Lista cięć pozostaje w projekcie.',
        'The reading is missing or has changed. Your cuts are still in the project.');
    setState(() => busy = true);
    IsoReferencePhoto? photo;
    try {
      final record = await scans.forProject(project.id, ref);
      if (!active()) return;
      final data = record?.envelope;
      if (data == null || data['result'] is! Map) {
        unavailable();
        return;
      }
      final scan = AiScanResult.fromEnvelope(data);
      final header = scan.titleBlock;
      final path = record?.imagePath;
      try {
        if (path == null) throw const FormatException();
        final root = await heatPhotosDirectory();
        final file = File(path);
        if (!p.equals(file.absolute.parent.path, root.absolute.path) ||
            !p.equals(p.dirname(await file.resolveSymbolicLinks()),
                await root.resolveSymbolicLinks())) {
          throw const FormatException();
        }
        if (!active()) return;
        photo = await IsoReferencePhoto.read(path);
      } catch (_) {
        message(
            'Przywróć zdjęcie w archiwum skanera ISO, aby porównać wymiary.',
            'Restore the photo in the ISO scanner history to compare dimensions.');
        return;
      }
      if (!active()) return;
      String? verified;
      if (data['localIso'] == true && data['localPins'] != null) {
        final pins = data['localPins'];
        final digest = await photo.fingerprint;
        if (!active()) return;
        if (pins is! Map || pins['sha256'] != digest) {
          message('Oryginalne zdjęcie się zmieniło. Przywróć właściwy plik w archiwum ISO.',
              'The original photo changed. Restore the matching file in ISO history.');
          return;
        }
        verified = digest;
      }
      final current = await scans.forProject(project.id, ref);
      if (!active()) return;
      if (current == null || current.imagePath != path) {
        unavailable();
        return;
      }
      final draft = await scans.readCuts(ref);
      if (!active()) return;
      final reading = StoredIsoReading.fromDraft(current, draft);
      final witnesses = <String, LocalIsoWitness>{};
      final boxes = verified == null || reading.invalidReview
          ? const <String, Rect>{}
          : cutPinBoxes(ref, scan, segments, reading.reviewed, verified,
              witnesses: witnesses);
      final preview = photo.preview;
      if (!mounted) return;
      // Do not carry a previous restore error over the photo controls.
      ScaffoldMessenger.of(context).removeCurrentSnackBar();
      await Navigator.of(context).push(ownerBoundPageRoute<void>(
          builder: (_) => _CompareCuts(
              project: project,
              segments: segments,
              preview: preview,
              boxes: boxes,
              witnesses: witnesses,
              reading: reading,
              header: header)));
    } catch (_) {
      unavailable();
    } finally {
      if (mounted) setState(() => busy = false);
      await photo?.preview.evict();
    }
  }

  @override
  Widget build(BuildContext context) => OutlinedButton.icon(
      key: const Key('cut-iso-source'),
      onPressed: busy ? null : open,
      icon: busy
          ? const SizedBox.square(
              dimension: 18, child: CircularProgressIndicator(strokeWidth: 2))
          : const Icon(Icons.image_search_outlined),
      label: Text(
          context.tr(pl: 'Porównaj z rysunkiem ISO', en: 'Check ISO drawing'),
          textAlign: TextAlign.center));
}

class _CompareCuts extends StatefulWidget {
  const _CompareCuts(
      {required this.project,
      required this.segments,
      required this.preview,
      required this.boxes,
      required this.witnesses,
      required this.reading,
      required this.header});
  final Project project;
  final List<Segment> segments;
  final ImageProvider preview;
  final Map<String, Rect> boxes;
  final Map<String, LocalIsoWitness> witnesses;
  final StoredIsoReading reading;
  final AiTitleBlock header;

  @override
  State<_CompareCuts> createState() => _CompareCutsState();
}

class _CompareCutsState extends State<_CompareCuts> {
  int index = 0;

  String sizeOf(Segment piece) {
    String size(double value) =>
        decimalDisplayText(value, stripTrailingZero: true);
    return 'Ø${size(piece.diameterMm)} × ${size(piece.wallThicknessMm)} mm';
  }

  void _move(int step) {
    final next = index + step;
    if (next >= 0 && next < widget.segments.length) {
      setState(() => index = next);
    }
  }

  Future<void> choose() async {
    final parts = widget.segments;
    final selected = await showOwnerBoundBottomSheet<int>(
        context: context,
        showDragHandle: true,
        builder: (context) => SafeArea(
            child: ListView.builder(
                shrinkWrap: true,
                itemCount: parts.length,
                itemBuilder: (context, i) {
                  final piece = parts[i];
                  return ListTile(
                      key: Key('cut-iso-piece-$i'),
                      selected: i == index,
                      leading: Icon(i == index
                          ? Icons.check_circle
                          : Icons.circle_outlined),
                      title: Text(segmentLabel(piece)),
                      subtitle: Wrap(spacing: 12, children: [
                        Text('CUT ${formatCutMm(piece.cutMm)} mm'),
                        Text(sizeOf(piece))
                      ]),
                      onTap: () => Navigator.of(context).pop(i));
                })));
    if (mounted && selected != null) setState(() => index = selected);
  }

  @override
  Widget build(BuildContext context) {
    String tr(String pl, String en) => context.tr(pl: pl, en: en);
    final theme = Theme.of(context);
    final header = widget.header;
    final project = widget.project;
    final length = widget.segments.length;
    final segment = widget.segments[index];
    final label = segmentLabel(segment);
    final spool = segment.spoolId;
    final details = [
      if (header.drawingNumber != null) header.drawingNumber!,
      if (header.sheet != null)
        tr('Arkusz ${header.sheet}', 'Sheet ${header.sheet}'),
      if (header.revision != null)
        tr('Rew. ${header.revision}', 'Rev. ${header.revision}'),
    ];
    // Compare against the same review as the archive, keeping the initial
    // reading available for checking. A cleared field must not restore OCR.
    final reading = widget.reading;
    final current = reading.titleBlock;
    bool differs(String? value, String? edited, String? original) {
      if (value == null || edited == null) {
        return edited != original && value != edited;
      }
      return value.trim() != edited.trim();
    }

    final mismatch = differs(
            project.lineNo, current.lineNumber, header.lineNumber) ||
        differs(project.isoNo, current.drawingNumber, header.drawingNumber) ||
        differs(project.isoRev, current.revision, header.revision) ||
        ((project.printedSheet != null || project.sheetEdited || current.sheet != header.sheet) &&
            project.printedSheet != current.sheet);
    final editedLabel = [
      tr('Arkusz po korekcie', 'Corrected sheet'),
      current.lineNumber,
      current.drawingNumber,
      if (current.sheet != null)
        tr('Arkusz ${current.sheet}', 'Sheet ${current.sheet}')
      else if (reading.sheetCleared)
        tr('Usunięto numer arkusza', 'Sheet number cleared'),
      if (current.revision != null)
        tr('Rew. ${current.revision}', 'Rev. ${current.revision}')
      else if (reading.revisionCleared)
        tr('Usunięto rewizję', 'Revision cleared'),
    ].whereType<String>().join(' · ');
    final offset = segment.isoMm - segment.cutMm;
    final sign = offset < 0 ? '+' : '−';
    String mm(double value) {
      final formatted = formatCutMm(value);
      return formatted.contains('.') || formatted == '—'
          ? formatted
          : '$formatted.0';
    }

    // A project may have been edited after import. Only attribute the whole
    // deduction to the ends when the saved values actually explain it.
    final split = segment.startValueMm + segment.endValueMm;
    final showEnds = offset > 0 &&
        (split - offset).abs() < 0.00001 &&
        segment.startValueMm >= 0 &&
        segment.endValueMm >= 0;
    final box = mismatch ? null : widget.boxes[segment.id];
    final pinned = hasCutPin(segment);
    final gaps = box == null ? 0 : verifiedCutGaps(segment, project.gapMm);
    return ScanPhotoComparison(
        key: pinned ? ValueKey(segment.id) : null,
        dimensions: [if (box != null) box],
        offlineWitnesses: {
          if (widget.witnesses[segment.id] case final w? when box != null) box:w,
        },
        title: tr('Rysunek ISO', 'ISO drawing'),
        preview: widget.preview,
        fields:
            Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          if (reading.invalidReview)
            Text(reading.notice(context)!,
                style: theme.textTheme.titleSmall
                    ?.copyWith(color: theme.colorScheme.error)),
          if (reading.corrected)
            Text(editedLabel, style: theme.textTheme.titleSmall),
          if (mismatch) ...[
            Text(
                tr('Dane projektu różnią się od odczytu. Sprawdź arkusz przed cięciem.',
                    'Project details differ from the reading. Verify the sheet before cutting.'),
                style: theme.textTheme.titleSmall
                    ?.copyWith(color: theme.colorScheme.error)),
            Text([
              tr('Projekt', 'Project'),
              project.lineNo,
              project.isoNo,
              if (project.printedSheet case final sheet?)
                tr('Arkusz $sheet', 'Sheet $sheet')
              else if (project.sheetEdited)
                tr('Bez numeru arkusza', 'No sheet number'),
              if (project.isoRev != null)
                tr('Rew. ${project.isoRev}', 'Rev. ${project.isoRev}')
            ].whereType<String>().join(' · ')),
            const Divider(),
          ],
          if (length > 1)
            Row(children: [
              IconButton.filledTonal(
                  key: const Key('cut-iso-prev'),
                  tooltip: tr('Poprzedni odcinek', 'Previous piece'),
                  onPressed: index > 0 ? () => _move(-1) : null,
                  icon: const Icon(Icons.chevron_left)),
              Expanded(
                  child: TextButton(
                      key: const Key('cut-iso-choose'),
                      onPressed: choose,
                      child: Wrap(
                          alignment: WrapAlignment.center,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            Text(
                                '${tr('Pozycja', 'Item')} ${index + 1} / $length',
                                textAlign: TextAlign.center),
                            const Icon(Icons.arrow_drop_down),
                          ]))),
              IconButton.filledTonal(
                  key: const Key('cut-iso-next'),
                  tooltip: tr('Następny odcinek', 'Next piece'),
                  onPressed:
                      index + 1 < length ? () => _move(1) : null,
                  icon: const Icon(Icons.chevron_right)),
            ]),
          if (pinned && box == null && !mismatch && !reading.invalidReview)
            Text(
                tr('Dane odcinka się zmieniły. Sprawdź wymiar na całym rysunku.',
                    'Piece details changed. Check the dimension on the full drawing.'),
                key: const Key('cut-iso-pin-stale'),
                style: theme.textTheme.titleSmall?.copyWith(color: theme.colorScheme.error)),
          const SizedBox(height: 8),
          Wrap(spacing: 12, children: [
            Text(
                [
                  label,
                  if (spool != null &&
                      segment.label != spool &&
                      !(segment.label?.startsWith('$spool/') ?? false))
                    spool
                ].join(' · '),
                style: theme.textTheme.titleSmall),
            Text(sizeOf(segment), style: theme.textTheme.titleSmall),
          ]),
          Text('CUT ${mm(segment.cutMm)} mm',
              style: theme.textTheme.headlineSmall?.copyWith(
                  color: theme.colorScheme.primary,
                  fontWeight: FontWeight.bold)),
          Text('ISO ${mm(segment.isoMm)} $sign ${mm(offset.abs())} mm',
              style: theme.textTheme.bodyLarge),
          if (showEnds || gaps > 0) ...[
            Wrap(spacing: 8, children: [
              Text(tr('Początek i koniec', 'Start and end'),
                  style: theme.textTheme.bodySmall),
              Text(
                  '${formatCutMm(segment.startValueMm)} + ${formatCutMm(segment.endValueMm)} mm',
                  style: theme.textTheme.labelMedium),
            ]),
            if (gaps > 0)
              Wrap(spacing: 8, children: [
                Text(tr('Szczelina na spoinę', 'Gap per weld'),
                    style: theme.textTheme.bodySmall),
                Text('$gaps × ${decimalDisplayText(project.gapMm, stripTrailingZero: true)} mm',
                    style: theme.textTheme.labelMedium),
              ]),
          ] else
            Text(
                tr('Wymiar z projektu i łączna korekta',
                    'Project dimension and total adjustment'),
                style: theme.textTheme.bodySmall),
          const Divider(height: 24),
          Text(
              reading.corrected || reading.invalidReview
                  ? tr('Pierwotny odczyt', 'Original reading')
                  : box != null && widget.witnesses[segment.id]?.entered == true
                      ? tr('Wymiar wpisany ręcznie', 'Manually entered length')
                      : tr('Odczyt z arkusza', 'Sheet reading'),
              style: theme.textTheme.labelLarge
                  ?.copyWith(color: theme.colorScheme.primary)),
          if (header.lineNumber != null)
            Text(header.lineNumber!, style: theme.textTheme.titleMedium),
          if (details.isNotEmpty) Text(details.join(' · ')),
          const SizedBox(height: 8),
          Text(
              tr('Sprawdź linię i rewizję. Zdjęcie jest dostępne wśród ${IsoScanDao.keep} ostatnich odczytów skanera.',
                  'Check the line and revision. The photo is available in the last ${IsoScanDao.keep} scanner readings.'),
              style: theme.textTheme.bodySmall),
        ]),
        actions: const []);
  }
}
