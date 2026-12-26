import 'dart:math' as math;

import 'package:flutter/material.dart';
import '../i18n/app_language.dart';
import '../services/iso_dimension_locations.dart';
import '../services/iso_scanner_ai.dart';
import '../services/local_iso_dimensions.dart';
import '../widgets/account_session_popup.dart';
import '../services/scan_directions.dart';
import '../services/scan_to_project.dart';
import '../widgets/iso_reference_photo.dart';
import '../widgets/scan_photo_comparison.dart';
import '../widgets/workshop_app_bar.dart';

class ScanDirectionsScreen extends StatefulWidget {
  const ScanDirectionsScreen(
      {super.key,
      required this.scan,
      required this.initial,
      this.planned = const [],
      this.backwards = const {},
      this.reverseOrder = false,
      this.original,
      this.sheet,
      this.imagePath});
  final AiScanResult scan;
  final AiScanResult? original;
  final ScanDirections initial;
  final ScanSheetView? sheet;
  final List<PlannedSegment> planned;
  final Set<String> backwards;
  final bool reverseOrder;
  final String? imagePath;
  @override
  State<ScanDirectionsScreen> createState() => _DirectionsState();
}

class _DirectionsState extends State<ScanDirectionsScreen> {
  late final runs = Map.of(widget.initial.runs),
      ports = Map.of(widget.initial.ports);
  late final outlets = Map.of(widget.initial.outlets);
  late final travel = Map.of(widget.initial.travelMm);
  late final checkedSlopes = Map.of(widget.initial.checkedSlopes);
  late final diagonals = <String>{
    for (final e in runs.entries)
      if (ScanDirections.diagonals.contains(e.value)) e.key,
  };
  final _firstPending = GlobalKey();
  final _slopeRows = <String, GlobalKey>{};

  void _focusSlope(String id) {
    // Removing the warning and jump above the row changes its scroll offset.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final row = _slopeRows[id]?.currentContext;
      if (row != null) {
        Scrollable.ensureVisible(row, alignment: .35);
      }
    });
  }

  late final _sheet = widget.sheet ?? ScanSheetView(widget.scan);
  SheetNorth? get _north => _sheet.north;
  late var checks = _sheet.review(widget.scan);

  void _turnSheet(int turns) {
    setState(() {
      if (turns != _sheet.turns) checkedSlopes.clear();
      _sheet.rotateTo(turns);
      checks = _sheet.review(widget.scan);
    });
  }

  Widget _northSelector() {
    final theme = Theme.of(context);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      const SizedBox(height: 10),
      Text(tr('Dokąd wskazuje strzałka N?', 'Which way does north point?'),
          style: theme.textTheme.titleSmall),
      const SizedBox(height: 4),
      Wrap(spacing: 8, runSpacing: 4, children: [
        for (final (bearing, icon, name) in [
          (SheetNorth.upLeft, Icons.north_west, tr('W lewo w górę', 'Up left')),
          (
            SheetNorth.upRight,
            Icons.north_east,
            tr('W prawo w górę', 'Up right')
          ),
          (
            SheetNorth.downLeft,
            Icons.south_west,
            tr('W lewo w dół', 'Down left')
          ),
          (
            SheetNorth.downRight,
            Icons.south_east,
            tr('W prawo w dół', 'Down right')
          ),
        ])
          IconButton.filledTonal(
            key: ValueKey('iso-north-${bearing.name}'),
            isSelected: _north == bearing,
            tooltip: name,
            style: IconButton.styleFrom(
              backgroundColor: _north == bearing
                  ? theme.colorScheme.primary
                  : theme.colorScheme.surfaceContainerHighest,
              foregroundColor: _north == bearing
                  ? theme.colorScheme.onPrimary
                  : theme.colorScheme.onSurface,
            ),
            onPressed: () => setState(() {
              checkedSlopes.clear();
              _sheet.north = _north == bearing ? null : bearing;
              checks = _sheet.review(widget.scan);
            }),
            icon: Icon(icon),
          ),
      ]),
      Text(
          _north == null
              ? tr('Ustaw tekst poziomo i wskaż północ, by porównać osie.',
                  'Turn the sheet upright and choose north to compare axes.')
              : tr(
                  'Porównujemy osie z liniami wymiarowymi. Zwrot wybierasz sam.',
                  'Axes are compared with dimension lines. Choose the travel direction yourself.'),
          style: theme.textTheme.bodySmall),
    ]);
  }

  late final candidates = ScanDirections.outletCandidates(widget.scan);
  late final endpoints = ScanDirections.terminalPorts(widget.scan);
  late final _outletAnchors = {
    for (final id in candidates.keys) id: GlobalKey(),
  };

  void _showOutlet(String id, {double alignment = .55}) {
    final row = _outletAnchors[id]?.currentContext;
    if (row != null) {
      Scrollable.ensureVisible(row,
          alignment: alignment, duration: const Duration(milliseconds: 220));
    }
  }

  Widget _outletGuide() {
    final theme = Theme.of(context);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      const SizedBox(height: 8),
      Text(tr('Rura czy wolny wylot kolana?', 'Pipe or open elbow port?'),
          style: theme.textTheme.titleSmall),
      Text(
          tr('Skan nie podał długości. Wybierz kolano i sprawdź, czy dalej biegnie rura.',
              'No length detected. Pick an elbow and check whether a pipe continues beyond it.'),
          style: theme.textTheme.bodySmall),
      Wrap(spacing: 8, children: [
        for (final s in _ordered)
          if (candidates[s.id] case final elbow?)
            ActionChip(
              key: ValueKey('iso-jump-outlet-${s.id}'),
              avatar: Icon(
                  outlets.containsKey(s.id)
                      ? Icons.check_circle_outline
                      : Icons.arrow_downward,
                  size: 18),
              label: Text(tr('Kolano $elbow', 'Elbow $elbow')),
              onPressed: () => _showOutlet(s.id),
            ),
      ]),
    ]);
  }

  // Use the same frozen pipe labels as the current 3D and CUT views.
  // Never identify a source stroke by its length or its array index.
  late final _parts = <String, (String, int, int)>{
    for (final pipe in widget.planned)
      for (final (i, id) in pipe.sourceParts.indexed)
        id: (pipe.label, i + 1, pipe.sourceParts.length),
  };
  late final _ordered = _routeOrder();

  List<AiSegment> _routeOrder() {
    final raw = widget.scan.segments.where((s) => !s.auxiliary).toList();
    final byId = {for (final s in raw) s.id: s};
    if (byId.length != raw.length) return raw;
    final ordered = [
      for (final id in _parts.keys)
        if (byId[id] case final s?) s,
      // Folded outlets must still be available to undo the choice.
      for (final s in raw)
        if (!_parts.containsKey(s.id)) s,
    ];
    return widget.reverseOrder ? ordered.reversed.toList() : ordered;
  }

  String _runName(String id) {
    final part = _parts[id];
    if (part == null) return id;
    final run = tr('Odcinek ${part.$1}', 'Run ${part.$1}');
    return part.$3 == 1
        ? run
        : tr('$run · część ${part.$2}/${part.$3}',
            '$run · part ${part.$2}/${part.$3}');
  }

  late final photo = _read();
  final _locations = IsoLocationCache();

  @override
  void dispose() {
    _locations.clear();
    super.dispose();
  }

  void _locate(AiSegment s, ImageProvider image, String title) {
    final original = widget.original ?? widget.scan;
    final trace = original.sourceHash == widget.scan.sourceHash
        ? IsoDimensionTrace.forPart(original, s.id)
        : null;
    final unlocated = original.printUnlocated(s.id);
    final check = unlocated
        ? s.userConfirmed
            ? IsoPrintCheck.entered
            : original.sharedPrints.contains(s.id)
                ? IsoPrintCheck.shared
                : IsoPrintCheck.unlocated
        : !widget.scan.printConflicts.contains(s.id)
            ? IsoPrintCheck.none
            : s.userConfirmed
                ? IsoPrintCheck.confirmed
                : IsoPrintCheck.disputed;
    Navigator.of(context).push(ownerBoundPageRoute<void>(
        builder: (_) => ScanPhotoComparison.photo(
              image: image,
              title: title,
              anchoredOnly: true,
              initialTurns: _sheet.turns,
              onPreviewTurn: _turnSheet,
              printCheck: check,
              trace: trace,
              lookup: trace == null || unlocated ? null : _locations,
              targetMm: scanDimensionMm(s),
              allowPlain:
                  original.titleBlock.units.trim().toLowerCase() == 'mm',
            )));
  }

  Future<ImageProvider?> _read() async {
    final path = widget.imagePath,
        hash = widget.scan.envelope?['isoSourceHash'];
    if (path == null || hash is! String) return null;
    try {
      final source = await IsoReferencePhoto.read(path);
      if (await source.fingerprint == hash) return source.preview;
    } catch (_) {/* A missing or replaced drawing must not guide the edit. */}
    return null;
  }

  String tr(String pl, String en) => context.tr(pl: pl, en: en);

  String _label(String code) => switch (code) {
        'UP' => tr('Góra', 'Up'),
        'DOWN' => tr('Dół', 'Down'),
        _ => code
            .replaceAll('+UP', tr(' góra', ' up'))
            .replaceAll('+DOWN', tr(' dół', ' down')),
      };

  String _components(String code, double length, {bool fixed = false}) {
    final parts = code.contains('+') ? code.split('+') : code.split('');
    final value = (length / math.sqrt2).toStringAsFixed(1);
    final number = tr(value.replaceAll('.', ','), value);
    final axes = parts.map((p) => '${_label(p)} $number mm').join(' · ');
    if (fixed) {
      return tr('Obliczone rzuty · $axes', 'Calculated projections · $axes');
    }
    return tr('Rzuty po zmianie · $axes', 'Updated projections · $axes');
  }

  // Only ordinary strokes can be traversed backwards. A free port
  // is always described outwards from its fitting.
  String _orient(String id, String code) =>
      widget.backwards.contains(id) ? ScanDirections.opposite(code) : code;

  Widget _row(String id, String title, String subtitle, Object? original,
      {bool port = false,
      Set<String>? allowed,
      String? branchTee,
      bool outlet = false,
      bool locked = false,
      String? slopeEvidence,
      double? slopeLength,
      VoidCallback? locate,
      AiSegment? singleProjection}) {
    final edits = outlet
        ? outlets
        : port
            ? ports
            : runs;
    String orient(String code) => port || outlet ? code : _orient(id, code);
    final raw =
        singleProjection == null ? ScanDirections.heading(original) : null;
    final axis = raw == null ? null : orient(raw);
    final confirm = singleProjection != null;
    final diagonal = !port && !outlet && diagonals.contains(id);
    String mm(double n) =>
        n.toStringAsFixed(2).replaceFirst(RegExp(r'\.?0+$'), '');
    final selection = edits[id] == null ? axis : orient(edits[id]!);
    final check = !outlet && (port ? checks.ports : checks.runs).contains(id);
    final incompatible =
        selection != null && allowed?.contains(selection) == false;
    final sheetAxis =
        port || outlet || locate == null || diagonal ? null : checks.axes[id];
    final mismatch = sheetAxis != null &&
        selection != null &&
        !sheetAxis.includes(selection);
    final theme = Theme.of(context);
    final key = outlet
        ? 'outlet'
        : port
            ? 'port'
            : 'run';
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      const Divider(height: 24),
      if (locate == null) ...[
        Text(title,
            style: theme.textTheme.titleSmall
                ?.copyWith(fontWeight: FontWeight.w800)),
        Text(subtitle, style: theme.textTheme.bodyMedium),
      ] else
        InkWell(
          key: ValueKey(port ? 'iso-find-port-$id' : 'iso-find-run-$id'),
          onTap: locate,
          borderRadius: BorderRadius.circular(12),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 48),
            child: Row(children: [
              Expanded(
                  child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                    Text(title,
                        style: theme.textTheme.titleSmall
                            ?.copyWith(fontWeight: FontWeight.w800)),
                    Text(subtitle, style: theme.textTheme.bodyMedium),
                  ])),
              const SizedBox(width: 6),
              Icon(Icons.image_search_outlined,
                  size: 20, color: theme.colorScheme.primary),
              const SizedBox(width: 5),
              Text(tr('Na rysunku', 'On sheet'),
                  style: theme.textTheme.labelLarge
                      ?.copyWith(color: theme.colorScheme.primary)),
            ]),
          ),
        ),
      if (mismatch)
        Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Text(
            switch (sheetAxis) {
              SheetAxis.eastWest => tr(
                  'Linia wymiaru sugeruje E lub W. Sprawdź zwrot.',
                  'Dimension line suggests E or W. Check the direction.'),
              SheetAxis.northSouth => tr(
                  'Linia wymiaru sugeruje N lub S. Sprawdź zwrot.',
                  'Dimension line suggests N or S. Check the direction.'),
              SheetAxis.vertical => tr(
                  'Linia wymiaru sugeruje pion. Sprawdź, czy rura idzie w górę, czy w dół.',
                  'Dimension line suggests a vertical run. Check whether it goes up or down.'),
            },
            key: ValueKey('iso-axis-hint-$id'),
            style: theme.textTheme.bodyMedium
                ?.copyWith(color: theme.colorScheme.error),
          ),
        ),
      if (branchTee != null)
        Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Text(
            incompatible
                ? tr(
                    'Trójnik $branchTee · ${_label(selection)} nie daje 90°. Sprawdź odejście.',
                    'Tee $branchTee · ${_label(selection)} does not give 90°. Check the branch.')
                : tr('Trójnik $branchTee · odejście pod kątem 90° do przelotu.',
                    'Tee $branchTee · branch at 90° to the through pipe.'),
            key: ValueKey('iso-tee-guide-$id'),
            style: theme.textTheme.bodyMedium?.copyWith(
                color: incompatible
                    ? theme.colorScheme.error
                    : theme.colorScheme.onSurfaceVariant),
          ),
        ),
      if (port)
        Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Text(
            allowed == null
                ? tr('Brak osi rury. Sprawdź kąt na rysunku.',
                    'Pipe direction unknown. Check the angle on the sheet.')
                : allowed.isEmpty
                    ? tr(
                        'Żadna z sześciu osi nie tworzy kąta 90°. Sprawdź rzuty rury.',
                        'None of the six axes forms a right angle. Check the pipe projections.')
                    : incompatible
                        ? tr(
                            '${_label(selection)} nie daje 90°. Zmień kierunek wylotu.',
                            '${_label(selection)} does not give 90°. Change the outlet direction.')
                        : tr('Dostępne są kierunki pod kątem 90° do rury.',
                            'Available directions are perpendicular to the pipe.'),
            key: ValueKey('iso-port-guide-$id'),
            style: theme.textTheme.bodySmall?.copyWith(
                color: incompatible || allowed?.isEmpty == true
                    ? theme.colorScheme.error
                    : theme.colorScheme.onSurfaceVariant),
          ),
        ),
      if (port && incompatible && edits.containsKey(id))
        TextButton.icon(
          key: ValueKey('iso-reset-port-$id'),
          onPressed: () => setState(() => edits.remove(id)),
          icon: const Icon(Icons.undo, size: 18),
          label: Text(tr('Cofnij wybór wylotu', 'Reset outlet choice')),
        ),
      if (slopeEvidence != null && axis != null && slopeLength != null)
        CheckboxListTile(
          key: ValueKey('iso-slope-$id'),
          contentPadding: EdgeInsets.zero,
          controlAffinity: ListTileControlAffinity.leading,
          value: checkedSlopes[id] == slopeEvidence,
          title: Text(
              tr('Potwierdzam skos 45° · ${_label(axis).replaceFirst(" ", " + ")}',
                  'Confirm 45° slope · ${_label(axis).replaceFirst(" ", " + ")}'),
              style: theme.textTheme.titleSmall),
          subtitle: Text(_components(axis, slopeLength, fixed: true)),
          onChanged: (yes) => setState(() {
            if (yes == true) {
              checkedSlopes[id] = slopeEvidence;
            } else {
              checkedSlopes.remove(id);
            }
            _focusSlope(id);
          }),
        ),
      if (check &&
          slopeEvidence == null &&
          !edits.containsKey(id) &&
          !incompatible &&
          allowed?.isEmpty != true)
        Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 10,
            children: [
              Text(
                locked
                    ? tr('Sprawdź rzuty i kąt na rysunku.',
                        'Check projections and angle on the sheet.')
                    : tr('Sprawdź kierunek', 'Check direction'),
                key: ValueKey('iso-pending-$key-$id'),
                style: theme.textTheme.labelLarge
                    ?.copyWith(color: theme.colorScheme.error),
              ),
              if (!locked && axis != null && !diagonal)
                TextButton.icon(
                  key: ValueKey('iso-confirm-$key-$id'),
                  icon: const Icon(Icons.check, size: 18),
                  label: Text(tr(
                      'Potwierdź ${_label(axis)}', 'Confirm ${_label(axis)}')),
                  onPressed: () => setState(() => edits[id] = orient(axis)),
                ),
            ],
          ),
        ),
      if (singleProjection != null) ...[
        const SizedBox(height: 8),
        Text(
          tr('Skan wskazuje tylko jeden rzut (${singleProjection.projections.keys.single} ${mm(singleProjection.projections.values.single)} mm). Sprawdź, czy linia wymiarowa biegnie wzdłuż rury.',
              'Only one projection in the scan (${singleProjection.projections.keys.single} ${mm(singleProjection.projections.values.single)} mm). Check whether the dimension line follows the pipe.'),
          style: theme.textTheme.bodySmall,
        ),
        CheckboxListTile(
          key: ValueKey('iso-travel-$id'),
          contentPadding: EdgeInsets.zero,
          controlAffinity: ListTileControlAffinity.leading,
          value: travel.containsKey(id),
          title: Text(tr(
              '${mm(scanDimensionMm(singleProjection)!)} mm to długość wzdłuż rury',
              '${mm(scanDimensionMm(singleProjection)!)} mm is the length along the pipe')),
          onChanged: (yes) => setState(() {
            runs.remove(id);
            if (yes == true) {
              travel[id] = scanDimensionMm(singleProjection)!;
              diagonals.add(id);
            } else {
              travel.remove(id);
              diagonals.remove(id);
            }
          }),
        ),
      ],
      if (locked && !confirm && slopeEvidence == null)
        Text(tr('Kierunek wynika z rzutu, skosu lub spadku.',
            'Direction follows projections, a skew or slope.')),
      if (!locked || travel.containsKey(id)) ...[
        const SizedBox(height: 6),
        Wrap(spacing: 4, runSpacing: 2, children: [
          if (!port &&
              !outlet &&
              (diagonal ||
                  allowed == null ||
                  allowed.any(ScanDirections.diagonals.contains)))
            ActionChip(
              key: ValueKey('iso-diagonal-$id'),
              avatar: const Icon(Icons.swap_horiz, size: 16),
              label: Text(
                  diagonal ? tr('Osie', 'Axes') : tr('Skos 45°', '45° offset')),
              onPressed: () => setState(() {
                if (diagonal) {
                  diagonals.remove(id);
                } else {
                  diagonals.add(id);
                }
              }),
            ),
          for (final code
              in diagonal ? ScanDirections.diagonals : ScanDirections.axes)
            if (allowed == null || allowed.contains(code))
              ChoiceChip(
                  key: ValueKey('iso-$key-$id-$code'),
                  showCheckmark: false,
                  padding:
                      const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
                  labelPadding: const EdgeInsets.symmetric(horizontal: 5),
                  label: Text(_label(code)),
                  selected: selection == code,
                  selectedColor: theme.colorScheme.primary,
                  labelStyle: TextStyle(
                      fontWeight: FontWeight.w700,
                      color: selection == code
                          ? theme.colorScheme.onPrimary
                          : theme.colorScheme.onSurface),
                  onSelected: (on) => setState(() {
                        if (outlet) {
                          edits[id] = code;
                        } else if (!on || (!check && axis == code)) {
                          edits.remove(id);
                        } else {
                          edits[id] = orient(code);
                        }
                      })),
        ]),
        if (diagonal && !ScanDirections.diagonals.contains(selection))
          Text(
              tr('Skos 45° · NE, NW, SE i SW w poziomie',
                  '45° offset · NE, NW, SE and SW in plan'),
              style: theme.textTheme.bodySmall),
        if (confirm && selection == null)
          Text(
              tr('${_runName(id)} · wybierz kierunek.',
                  '${_runName(id)} · choose a direction.'),
              style: theme.textTheme.bodySmall
                  ?.copyWith(color: theme.colorScheme.error))
        else if (confirm)
          Text(
              tr('Kierunek · ${_label(selection!)}',
                  'Direction · ${_label(selection)}'),
              style: theme.textTheme.bodySmall)
        else if (!outlet && !incompatible && edits.containsKey(id))
          Text(
              check && selection == axis && selection != null
                  ? tr('Potwierdzono ${_label(selection)}',
                      'Confirmed ${_label(selection)}')
                  : tr(
                      'Kierunek ${_label(selection!)} · skan ${axis == null ? "?" : _label(axis)}',
                      'Direction ${_label(selection)} · scan ${axis == null ? "?" : _label(axis)}'),
              style: theme.textTheme.bodySmall)
        else if (selection == null || selection.isEmpty)
          Text(tr('Brak kierunku na skanie', 'No direction in scan'),
              style: theme.textTheme.bodySmall),
      ]
    ]);
  }

  Widget _offsetGuide(String id, List<ScanOffsetBend> bends) {
    final theme = Theme.of(context);
    final selected = runs[id];
    final possible = [
      for (final code in [...ScanDirections.axes, ...ScanDirections.diagonals])
        if (bends.every((b) => b.fits(_orient(id, code)))) _label(code),
    ];
    String degrees(double angle) {
      if (!angle.isFinite) return '?';
      final number = localIsoNumber((angle * 10).round() / 10);
      return '${tr(number.replaceAll('.', ','), number)}°';
    }

    return Padding(
      key: ValueKey('iso-offset-guide-$id'),
      padding: const EdgeInsets.only(top: 6, bottom: 4),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        if (selected != null)
          for (final b in bends.where((b) => !b.fits(selected)))
            Text(
              tr('${b.elbowId} · ${degrees(b.angle(selected))} zamiast ${degrees(b.expected)}',
                  '${b.elbowId} · ${degrees(b.angle(selected))} instead of ${degrees(b.expected)}'),
              style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.error, fontWeight: FontWeight.w700),
            ),
        Text(
            possible.isEmpty
                ? tr(
                    'Brak pasującego kierunku. Sprawdź sąsiednie odcinki i kąty kolan.',
                    'No matching direction. Check adjoining runs and elbow angles.')
                : tr(
                    'Do kątów kolan pasują ${possible.join(', ')}. Sprawdź na rysunku.',
                    'Elbow angles allow ${possible.join(', ')}. Check the drawing.'),
            style: theme.textTheme.bodySmall),
      ]),
    );
  }

  Widget _run(AiSegment s, ImageProvider? image, List<ScanOffsetBend>? bends,
      String? slopeEvidence, ({String tee, Set<String> choices})? guide) {
    final editable = ScanDirections.canEdit(s) ||
        ScanDirections.canReviewVector(s, checks.runs);
    final branch = editable && !outlets.containsKey(s.id) ? guide : null;
    final elbow = candidates[s.id];
    final folded = outlets.containsKey(s.id);
    final reverse = !folded && widget.backwards.contains(s.id);
    final from = reverse ? s.toId : s.fromId;
    final to = reverse ? s.fromId : s.toId;
    final open = tr('wolnego końca', 'open end');
    String node(String? id) {
      final name = widget.scan.openEndName(id);
      if (name != null) return tr('końca $name', 'end $name');
      return id == null || id.isEmpty ? open : id;
    }

    final mm = scanDimensionMm(s);
    final length = mm == null
        ? tr('brak wymiaru', 'no dimension')
        : '${tr(localIsoNumber(mm).replaceAll('.', ','), localIsoNumber(mm))} mm';
    final title = '${_runName(s.id)} · $length';
    final overall = widget.scan.overallDimensions
        .where((d) =>
            d.confidence == AiConfidence.high &&
            d.valueMm != null &&
            mm != null &&
            (d.valueMm! - mm).abs() < .01 &&
            ScanDirections.axis(d.axis) != null &&
            ((d.fromId == s.fromId && d.toId == s.toId) ||
                (d.toId == s.fromId && d.fromId == s.toId)))
        .singleOrNull;
    final hint = ScanDirections.axis(overall?.axis);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      _row(
          s.id,
          folded ? tr('Kolano $elbow · wylot', 'Elbow $elbow · outlet') : title,
          folded
              ? tr('Od $elbow do wolnego końca', 'From $elbow to open end')
              : tr('Od ${node(from)} do ${node(to)}',
                  'From ${node(from)} to ${node(to)}'),
          folded ? ScanDirections.outward(s, s.direction) : s.direction,
          locate: image == null || folded || mm == null
              ? null
              : () => _locate(s, image, title),
          outlet: folded,
          slopeEvidence: slopeEvidence,
          slopeLength: mm,
          singleProjection: ScanDirections.canConfirmTravel(s) ? s : null,
          allowed: branch?.choices,
          branchTee: branch?.tee,
          locked: !editable),
      if (!folded &&
          !s.userConfirmed &&
          (widget.scan.printConflicts.contains(s.id) ||
              widget.scan.printUnlocated(s.id)))
        Text(
            tr('Sprawdź wymiar przed cięciem.',
                'Check the dimension before cutting.'),
            key: ValueKey('iso-direction-check-${s.id}'),
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: Theme.of(context).colorScheme.error,
                fontWeight: FontWeight.w600)),
      if (bends != null) _offsetGuide(s.id, bends),
      if (!folded &&
          mm != null &&
          ScanDirections.diagonals.contains(runs[s.id]) &&
          (bends == null || bends.every((b) => b.fits(runs[s.id]!))))
        Text(_components(_orient(s.id, runs[s.id]!), mm),
            style: Theme.of(context)
                .textTheme
                .bodySmall
                ?.copyWith(fontWeight: FontWeight.w700)),
      if (hint != null && !folded)
        Text(
            tr('Wymiar całkowity ma oznaczenie $hint. Sprawdź zwrot ze strzałką N.',
                'Overall dimension is marked $hint. Check the direction against north.'),
            style: Theme.of(context).textTheme.bodySmall),
      if (elbow != null)
        KeyedSubtree(
          key: _outletAnchors[s.id],
          child: CheckboxListTile(
              key: ValueKey('iso-outlet-toggle-${s.id}'),
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
              value: folded,
              title: Text(
                  tr('To wolny wylot kolana $elbow',
                      'This is the open port of $elbow'),
                  style: Theme.of(context).textTheme.titleSmall),
              subtitle: Text(folded
                  ? tr(
                      '${s.id} pominięty w CUT. Kierunek licz od kolana na zewnątrz.',
                      '${s.id} excluded from CUT. Set the direction out of the elbow.')
                  : tr('Zaznacz tylko wtedy, gdy za kolanem nie ma rury.',
                      'Select only if there is no pipe beyond the elbow.')),
              onChanged: (yes) => setState(() {
                    if (yes == true) {
                      outlets[s.id] = ScanDirections.outward(
                              s, runs[s.id] ?? s.direction) ??
                          '';
                      // Folding removes the pipe controls above the tile.
                      // Keep the new outward direction in view.
                      WidgetsBinding.instance.addPostFrameCallback((_) {
                        if (mounted && outlets.containsKey(s.id)) {
                          _showOutlet(s.id, alignment: 1);
                        }
                      });
                    } else {
                      outlets.remove(s.id);
                    }
                  })),
        ),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final title = tr('Kierunki 3D', '3D directions');
    final value = ScanDirections(
        runs: {
          for (final e in runs.entries)
            if (!outlets.containsKey(e.key)) e.key: e.value
        },
        ports: ports,
        outlets: outlets,
        travelMm: travel,
        checkedSlopes: checkedSlopes);
    final evidence = value.slopeEvidence(widget.scan, checks.runs);
    checkedSlopes.removeWhere((id, token) => evidence[id] != token);
    final valid = value.validFor(widget.scan);
    final bends = value.offsetBends(widget.scan)
      ..removeWhere((id, _) =>
          !travel.containsKey(id) &&
          !diagonals.contains(id) &&
          !ScanDirections.diagonals.contains(runs[id]));
    final badTurn = bends.keys.where((id) {
      final code = runs[id];
      return code != null &&
          (travel.containsKey(id) || ScanDirections.diagonals.contains(code)) &&
          bends[id]!.any((b) => !b.fits(code));
    }).firstOrNull;
    final guides = value.teeChoices(widget.scan);
    final badTee = guides.keys
        .where((id) =>
            runs.containsKey(id) && !guides[id]!.choices.contains(runs[id]))
        .firstOrNull;
    final pending = checks.pending(value);
    final terminal =
        widget.scan.components.where((c) => endpoints.contains(c.id)).toList();
    final stale = terminal
        .where((c) => ports.containsKey(c.id) && checks.needsPort(c.id, value))
        .firstOrNull;
    final index = stale != null
        ? -1
        : _ordered.indexWhere((s) =>
            checks.runs.contains(s.id) &&
            !checkedSlopes.containsKey(s.id) &&
            !runs.containsKey(s.id) &&
            !outlets.containsKey(s.id));
    final port = stale != null
        ? terminal.indexOf(stale)
        : index >= 0
            ? -1
            : terminal.indexWhere(
                (c) => checks.ports.contains(c.id) && !ports.containsKey(c.id));
    final jump = index > 0
        ? _runName(_ordered[index].id)
        : port >= 0
            ? tr('Kolano ${terminal[port].id}', 'Elbow ${terminal[port].id}')
            : null;
    Widget target(bool first, Widget child) => first && jump != null
        ? KeyedSubtree(key: _firstPending, child: child)
        : child;
    final conflict = valid ? null : value.invalidOutlet(widget.scan);
    Widget portRow(AiComponent c, ImageProvider? image) {
      final adjacent = checks.terminalRuns[c.id];
      final title = tr('Kolano ${c.id} · 90°', 'Elbow ${c.id} · 90°');
      final locate = image == null ||
              adjacent == null ||
              scanDimensionMm(adjacent) == null
          ? null
          : () =>
              _locate(adjacent, image, '${c.id} · ${_runName(adjacent.id)}');
      return _row(
        c.id,
        title,
        tr('Od ${c.id} do wolnego końca', 'From ${c.id} to open end'),
        c.freeDirection,
        port: true,
        allowed: adjacent == null ? null : value.perpendicularAxes(adjacent),
        locate: locate,
      );
    }

    Widget fields(ImageProvider? image) =>
        Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          if (pending > 0)
            Text(
              stale != null
                  ? tr(
                      'Kolano ${stale.id} · po zmianie osi sprawdź kąt wylotu.',
                      'Elbow ${stale.id} · check the outlet angle after the axis change.')
                  : port >= 0
                      ? tr(
                          'Sprawdź wyloty kolan ($pending). Na rysunku znajdź krótką linię od kolana do wolnego końca. Wybierz jej kierunek.',
                          'Check elbow outlets ($pending). Find the short line from the elbow to the open end. Select its direction.')
                      : tr(
                          'Niepewne kierunki ($pending). Porównaj oba końce ze strzałką N. Potwierdź kierunek lub wybierz inny.',
                          'Uncertain directions ($pending). Compare both ends with the north arrow. Confirm the direction or choose another.'),
              key: const Key('iso-directions-pending'),
            )
          else
            Text(tr(
                'Odszukaj strzałkę N na rysunku. Sprawdzaj odcinki od początku trasy. Przy każdym zobaczysz, skąd i dokąd prowadzi.',
                'Find the north arrow on the drawing. Follow the route from the start. Each run shows where it starts and ends.')),
          const SizedBox(height: 6),
          Text(
              tr('N północ · S południe · E wschód · W zachód',
                  'N north · S south · E east · W west'),
              style: Theme.of(context).textTheme.bodySmall),
          if (image != null && widget.scan.envelope?['isoInputSize'] is List)
            _northSelector(),
          if (jump != null)
            TextButton.icon(
              key: const Key('iso-jump-pending'),
              icon: const Icon(Icons.arrow_downward, size: 18),
              label: Text(tr('Przejdź do · $jump', 'Go to · $jump')),
              onPressed: () {
                final row = _firstPending.currentContext;
                if (row != null) {
                  Scrollable.ensureVisible(row,
                      duration: const Duration(milliseconds: 220));
                }
              },
            ),
          if (candidates.isNotEmpty) _outletGuide(),
          for (final (i, s) in _ordered.indexed)
            target(
                i == index,
                KeyedSubtree(
                    key: evidence.containsKey(s.id)
                        ? _slopeRows.putIfAbsent(s.id, () => GlobalKey())
                        : null,
                    child: _run(
                        s, image, bends[s.id], evidence[s.id], guides[s.id]))),
          for (final (i, c) in terminal.indexed)
            target(i == port, portRow(c, image)),
          const SizedBox(height: 12),
          if (stale != null)
            Text(
              tr('Kolano ${stale.id} · popraw kierunek wylotu przed podglądem.',
                  'Elbow ${stale.id} · correct the outlet direction before previewing.'),
              key: const Key('iso-port-conflict'),
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          if (conflict != null)
            Text(
                tr('Kolano ${candidates[conflict]} · wybierz kierunek wylotu prostopadły do rury.',
                    'Elbow ${candidates[conflict]} · select an outlet perpendicular to the pipe.'),
                style: TextStyle(color: Theme.of(context).colorScheme.error)),
          if (badTurn != null)
            Text(
                tr('${_runName(badTurn)} · sprawdź kierunki przy kolanach.',
                    '${_runName(badTurn)} · check directions at the elbows.'),
                key: const Key('iso-offset-conflict'),
                style: TextStyle(color: Theme.of(context).colorScheme.error)),
          if (badTee != null)
            Text(
                tr('${_runName(badTee)} · popraw odejście trójnika ${guides[badTee]!.tee}.',
                    '${_runName(badTee)} · correct branch at tee ${guides[badTee]!.tee}.'),
                key: const Key('iso-tee-conflict'),
                style: TextStyle(color: Theme.of(context).colorScheme.error)),
          if (stale == null &&
              conflict == null &&
              badTurn == null &&
              badTee == null)
            Text(
                tr('Po zastosowaniu sprawdź ostrzeżenia 3D i listę cięć.',
                    'After applying, review 3D warnings and the cut list.'),
                style: Theme.of(context).textTheme.bodySmall)
        ]);

    final actions = [
      TextButton(
          onPressed: value.isEmpty
              ? null
              : () => setState(() {
                    runs.clear();
                    travel.clear();
                    checkedSlopes.clear();
                    diagonals.clear();
                    ports.clear();
                    outlets.clear();
                  }),
          child: Text(tr('Przywróć skan', 'Reset to scan'))),
      FilledButton.icon(
          key: const Key('iso-directions-apply'),
          onPressed: valid && stale == null && badTurn == null && badTee == null
              ? () => Navigator.pop(context, value)
              : null,
          icon: const Icon(Icons.view_in_ar_outlined),
          label: Text(tr('Pokaż w 3D', 'View in 3D')))
    ];
    return FutureBuilder<ImageProvider?>(
        future: photo,
        builder: (ctx, snap) {
          if (snap.connectionState != ConnectionState.done) {
            return Scaffold(
                appBar: workshopAppBar(context, title: Text(title)),
                body: const Center(child: CircularProgressIndicator()));
          }
          if (snap.data != null) {
            return ScanPhotoComparison(
                preview: snap.data,
                initialTurns: _sheet.turns,
                onPreviewTurn: _turnSheet,
                title: title,
                fields: fields(snap.data),
                actions: actions);
          }
          return Scaffold(
              appBar: workshopAppBar(context, title: Text(title)),
              body: SafeArea(
                  child: Center(
                      child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 620),
                          child: ListView(
                              padding: const EdgeInsets.all(16),
                              children: [
                                if (widget.imagePath != null)
                                  Text(tr(
                                      'Nie udało się potwierdzić zdjęcia. Porównaj z oryginałem.',
                                      'Could not verify the photo. Check the original drawing.')),
                                fields(null),
                                const SizedBox(height: 16),
                                Wrap(
                                    spacing: 8,
                                    alignment: WrapAlignment.end,
                                    children: actions)
                              ])))));
        });
  }
}
