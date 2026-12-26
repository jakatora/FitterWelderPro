import 'package:flutter/material.dart';
import '../services/iso_dimension_locations.dart';
import '../services/iso_route_tracer.dart';
import '../services/iso_scanner_ai.dart';
import '../services/local_iso_dimensions.dart';
import '../services/scan_to_project.dart';
import 'iso_reference_photo.dart';
import 'iso_sheet_labels.dart';

/// Pins use the same route order and segment IDs as the correction editor.
/// An OCR value by itself (even a unique value) never locates a pipe.
class IsoScanLabels extends StatelessWidget {
  const IsoScanLabels(
      {super.key,
      required this.photo,
      required this.scan,
      required this.rows,
      required this.onOpen,
      this.index,
      this.hints = const {},
      this.disputes = const {},
      this.blanks = const {}});
  final IsoReferencePhoto photo;
  final AiScanResult scan;
  final List<AiSegment> rows;
  final IsoPhotoIndex? index;
  final Map<String, IsoDimensionTrace> hints, disputes;
  final Map<String, IsoUnreadLine> blanks;
  final void Function(AiSegment, int) onOpen;

  @override
  Widget build(BuildContext context) => FutureBuilder<String>(
      key: ObjectKey(photo),
      future: photo.fingerprint,
      builder: (_, state) {
        final hash = state.data;
        if (hash == null ||
            state.connectionState != ConnectionState.done ||
            scan.sourceHash != null && scan.sourceHash != hash) {
          return const SizedBox.shrink();
        }
        final pins = <IsoSheetPin>[];
        final tracedInputs = <OfflineIsoPrint>[];
        final numbers =
            localSheetNumbers(scan, [for (final row in rows) row.id]);
        for (final (i, part) in rows.indexed) {
          final id = part.id;
          if (part.auxiliary ||
              id.isEmpty ||
              scan.printConflicts.contains(id) ||
              scan.printUnlocated(id) ||
              rows.where((s) => s.id == id).length != 1) {
            continue;
          }
          final local = localIsoReviewPin(scan, part);
          final measured = scanDimensionMm(part);
          final trace = IsoDimensionTrace.forReading(scan, part) ??
              index?.traceFor(scan, part);
          final manual = IsoUnreadLine.forReading(scan, part);
          final hint =
              part.userConfirmed || measured != null ? null : hints[id];
          final blank =
              part.userConfirmed || measured != null ? null : blanks[id];
          final anchor = local?.hash == hash
              ? local!.box.center
              : trace?.hash == hash && trace?.mm == measured
                  ? trace!.label
                  : manual?.location.hash == hash
                      ? manual!.label
                      : hint?.hash == hash
                          ? hint!.label
                          : blank?.location.hash == hash
                              ? blank!.label
                              : null;
          if (anchor == null) continue;
          final witness = local?.hash == hash
              ? localIsoWitness(scan, id, local!.mm)
              : null;
          final pipe = witness?.pipe ??
              (manual?.location.hash == hash ? manual!.location.pipe : null) ??
              (blank?.location.hash == hash ? blank!.location.pipe : null);
          if (witness != null && local != null) {
            tracedInputs.add((
              box: local.box,
              readings: measured != null ? [measured] : const [],
              witness: witness,
            ));
          }
          final value = measured ?? hint?.mm;
          final uncertain = measured == null ||
              disputes.containsKey(id) ||
              scanDimensionMismatch(part) ||
              scanProjectionMismatch(part);
          final label = value == null
              ? '?'
              : '${localIsoNumber(value)} mm${uncertain ? " ?" : ""}';
          final number = numbers[id] ?? i + 1;
          pins.add(IsoSheetPin(
            ValueKey('iso-sheet-$id'),
            number,
            label,
            anchor,
            () => onOpen(part, number),
            uncertain: uncertain,
            checked: part.userConfirmed,
            color: isoSegmentColor(number),
            pipe: pipe == null ? null : (a: pipe.a, b: pipe.b),
          ));
        }
        final components = <IsoSheetComponentMarker>[];
        if (tracedInputs.length >= 2) {
          final route = traceIsoRoute(tracedInputs);
          for (final v in route.valves) {
            components.add(IsoSheetComponentMarker(
              at: v.midpoint,
              color: switch (v.kind) {
                IsoRouteComponentKind.reducer => const Color(0xff00838f),
                IsoRouteComponentKind.flange => const Color(0xff455a64),
                _ => const Color(0xffe65100),
              },
              diamond: true,
            ));
          }
          for (final n in route.nodes) {
            if (n.kind == IsoRouteComponentKind.tee) {
              components.add(IsoSheetComponentMarker(
                at: n.position,
                color: const Color(0xff6a1b9a),
              ));
            } else if (n.kind == IsoRouteComponentKind.elbow45) {
              components.add(IsoSheetComponentMarker(
                at: n.position,
                color: const Color(0xff00796b),
              ));
            } else if (n.kind == IsoRouteComponentKind.reducer) {
              components.add(IsoSheetComponentMarker(
                at: n.position,
                color: const Color(0xff00838f),
                diamond: true,
              ));
            } else if (n.kind == IsoRouteComponentKind.flange) {
              components.add(IsoSheetComponentMarker(
                at: n.position,
                color: const Color(0xff455a64),
                diamond: true,
              ));
            }
          }
        }
        return IgnorePointer(
            ignoring: pins.isEmpty,
            child: IsoSheetLabels(
              photoSize: photo.size,
              pins: pins,
              components: components,
            ));
      });
}
