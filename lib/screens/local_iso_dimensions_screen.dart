import 'dart:typed_data';
import '../services/local_iso_offset.dart';
import 'local_iso_offset_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import '../services/iso_dimension_locations.dart';
export '../services/iso_dimension_locations.dart'
    show localIsoHints, readLocalIsoLengths;
import '../features/pid_model/pid_ocr_progress.dart' show PidOcrProgress;
import '../i18n/app_language.dart';
import '../widgets/number_field.dart'
    show numberInputFormatters, numberKeyboard;
import '../services/iso_scanner_ai.dart';
import '../services/iso_route_tracer.dart';
import '../services/local_iso_dimensions.dart';
import '../widgets/account_session_popup.dart';
import '../widgets/iso_reference_photo.dart';
import '../widgets/iso_print_detail.dart';
import '../widgets/iso_sheet_labels.dart';
import '../widgets/scan_photo_comparison.dart';
import '../widgets/workshop_app_bar.dart';

class LocalIsoDimensionsScreen extends StatefulWidget {
  const LocalIsoDimensionsScreen(
      {super.key,
      required this.photo,
      this.readPage = readOfflineIsoPage,
      this.reader});
  final IsoReferencePhoto photo;
  final Future<OfflineIsoPage> Function(Uint8List, ValueChanged<int>) readPage;
  // Text-only readers do not supply dimension lines.
  final Future<IsoLocations> Function(Uint8List, ValueChanged<int>)? reader;

  @override
  State<LocalIsoDimensionsScreen> createState() => _LocalIsoDimensionsState();
}

String _endName(BuildContext context, LocalIsoEnd end) => switch (end) {
      LocalIsoEnd.open => context.tr(pl: 'Koniec rury', en: 'Pipe end'),
      LocalIsoEnd.elbow90 =>
        context.tr(pl: 'Kolano 90° LR', en: '90° LR elbow'),
      LocalIsoEnd.elbow45 =>
        context.tr(pl: 'Kolano 45° LR', en: '45° LR elbow'),
      LocalIsoEnd.tee =>
        context.tr(pl: 'Trójnik równy BW', en: 'Equal BW tee'),
      LocalIsoEnd.valve =>
        context.tr(pl: 'Zawór (czoło)', en: 'Valve (face)'),
      LocalIsoEnd.reducer =>
        context.tr(pl: 'Redukcja BW', en: 'BW reducer'),
      LocalIsoEnd.flange =>
        context.tr(pl: 'Kołnierz WN cl.150', en: 'WN flange cl.150'),
      LocalIsoEnd.other =>
        context.tr(pl: 'Inny · do ustalenia', en: 'Other · check later'),
    };

const List<String> _isoDirections = [
  'N',
  'S',
  'E',
  'W',
  'NE',
  'NW',
  'SE',
  'SW',
  'UP',
  'DOWN',
];

String _directionName(BuildContext context, String? dir) => switch (dir) {
      'N' => context.tr(pl: 'Północ (N)', en: 'North (N)'),
      'S' => context.tr(pl: 'Południe (S)', en: 'South (S)'),
      'E' => context.tr(pl: 'Wschód (E)', en: 'East (E)'),
      'W' => context.tr(pl: 'Zachód (W)', en: 'West (W)'),
      'NE' => context.tr(pl: 'Płn.-Wsch. (NE)', en: 'Northeast (NE)'),
      'NW' => context.tr(pl: 'Płn.-Zach. (NW)', en: 'Northwest (NW)'),
      'SE' => context.tr(pl: 'Płd.-Wsch. (SE)', en: 'Southeast (SE)'),
      'SW' => context.tr(pl: 'Płd.-Zach. (SW)', en: 'Southwest (SW)'),
      'UP' => context.tr(pl: 'Góra (UP)', en: 'Up (UP)'),
      'DOWN' => context.tr(pl: 'Dół (DOWN)', en: 'Down (DOWN)'),
      _ => context.tr(pl: 'Nieokreślony', en: 'Unspecified'),
    };

typedef _PlacedRun = ({
  LocalIsoRun run,
  Rect? pin,
  LocalIsoWitness? offset,
  String? direction,
  LocalIsoDimensionMode mode,
});

enum _RunDialogAction { save, saveAndNext, skip, prev, delete }

typedef _RunDialogResult = ({
  _RunDialogAction action,
  _PlacedRun? placed,
  double gapMm,
});

LocalIsoEnd _endFromComponent(IsoRouteComponentKind kind) => switch (kind) {
      IsoRouteComponentKind.open ||
      IsoRouteComponentKind.inlineJoint =>
        LocalIsoEnd.open,
      IsoRouteComponentKind.elbow90 => LocalIsoEnd.elbow90,
      IsoRouteComponentKind.elbow45 => LocalIsoEnd.elbow45,
      IsoRouteComponentKind.tee => LocalIsoEnd.tee,
      IsoRouteComponentKind.valve => LocalIsoEnd.valve,
      IsoRouteComponentKind.reducer => LocalIsoEnd.reducer,
      IsoRouteComponentKind.flange => LocalIsoEnd.flange,
    };

class _LocalIsoDimensionsState extends State<LocalIsoDimensionsScreen> {
  final _runs = <_PlacedRun>[];
  double _projectGapMm = 0;
  final _drawing = TextEditingController(),
      _sheet = TextEditingController(),
      _revision = TextEditingController();
  IsoLocations? _strict, _all;
  List<OfflineIsoPrint> _prints = const [];
  IsoLocations _excluded = const {};
  bool _routeReversed = false;
  bool _includeNumbers = false;
  Rect? _activePin;
  bool _showBodies = false;

  IsoTracedRoute _tracedRoute(List<OfflineIsoPrint> prints) =>
      traceIsoRoute(prints, reversed: _routeReversed);

  void _flipRoute() {
    if (_prints.length < 2) return;
    setState(() {
      _routeReversed = !_routeReversed;
      final flipped = _tracedRoute(_prints);
      _prints = flipped.orderedPrints;
      if (_runs.isNotEmpty) {
        final segByBox = {for (final s in flipped.segments) s.print.box: s};
        final orderIdx = {
          for (final (i, p) in _prints.indexed) p.box: i,
        };
        for (var i = 0; i < _runs.length; i++) {
          final placed = _runs[i];
          final seg = placed.pin == null ? null : segByBox[placed.pin];
          if (seg != null && seg.isMainRun) {
            // Reverse the fitter's correction, including an explicit blank.
            const opposite = {
              'N': 'S', 'S': 'N', 'E': 'W', 'W': 'E',
              'NE': 'SW', 'SW': 'NE', 'NW': 'SE', 'SE': 'NW',
              'UP': 'DOWN', 'DOWN': 'UP',
            };
            _runs[i] = (
              run: (
                mm: placed.run.mm,
                dn: placed.run.dn,
                start: placed.run.end,
                end: placed.run.start,
              ),
              pin: placed.pin,
              offset: placed.offset,
              direction: opposite[placed.direction],
              mode: placed.mode,
            );
          }
        }
        final manual = _runs.where((r) => !orderIdx.containsKey(r.pin)).toList();
        _runs.removeWhere((r) => !orderIdx.containsKey(r.pin));
        _runs.sort((a, b) => orderIdx[a.pin]!.compareTo(orderIdx[b.pin]!));
        _runs.addAll(manual);
      }
    });
  }
  // A line without OCR proposes no value. Its input requires explicit mm.
  bool _explicit(OfflineIsoPrint p) =>
      p.witness.unread ||
      (p.witness.isOffset
          ? p.witness.legs
              .every((leg) => _strict?[leg.mm]?.contains(leg.box) == true)
          : p.readings.length == 1 &&
              _strict?[p.readings.single]?.contains(p.box) == true);
  bool get _hasPlain =>
      _strict != null &&
      _all != null &&
      (_prints.any((p) => !_explicit(p)) ||
          _all!.entries.any((e) =>
              e.value.isNotEmpty &&
              (_strict![e.key]?.length ?? 0) < e.value.length));
  Map<Rect, LocalIsoWitness> get _witnesses =>
      {for (final p in _prints) p.box: p.witness};

  IsoLocations? get _lengths {
    final values = _includeNumbers ? _all : _strict;
    if (values == null || _excluded.isEmpty) return values;
    final result = <double, List<Rect>>{};
    for (final e in values.entries) {
      final skip = _excluded[e.key];
      if (skip == null) {
        result[e.key] = e.value;
      } else {
        final rest =
            e.value.where((r) => !skip.any((b) => b.overlaps(r))).toList();
        if (rest.isNotEmpty) result[e.key] = rest;
      }
    }
    return result;
  }

  int _passes = 0;
  static const _total = PidOcrProgress.orientations;
  bool _failed = false;
  bool _showAll = false;
  bool _showUnlinked = false;
  final _latest = GlobalKey();
  int? _latestIndex;

  // Direct taps, sequential review and undo all follow the drawing, even
  // with repeated values. Independent entries retain their relative order.
  int _insertRun(_PlacedRun entry, {int? restoreAt}) {
    final slot = _prints.indexWhere((p) => p.box == entry.pin);
    var index = (restoreAt ?? _runs.length).clamp(0, _runs.length);
    if (slot >= 0) {
      final preceding = _prints.take(slot).map((p) => p.box).toSet();
      index = _runs.indexWhere((r) => !preceding.contains(r.pin));
      if (index < 0) index = _runs.length;
    }
    _runs.insert(index, entry);
    return index;
  }
  bool _leaving = false;
  String tr(String pl, String en) => context.tr(pl: pl, en: en);

  @override
  void initState() {
    super.initState();
    _read();
  }

  Future<void> _read() async {
    try {
      void progress(int count) {
        if (mounted && _lengths == null && count > _passes && count <= _total) {
          setState(() => _passes = count);
        }
      }

      final reader = widget.reader;
      if (reader != null) {
        final result = await reader(widget.photo.bytes, progress);
        if (mounted) setState(() => _strict = result);
        return;
      }
      final page = await widget.readPage(widget.photo.bytes, progress);
      if (mounted) {
        setState(() {
          _all = page.all;
          // Number a verified tee in walk order, or trace the route
          // sequentially from start to end across elbows, tees, and valves.
          final traced = traceIsoRoute(page.prints);
          final keepChainOrder =
              LocalIsoChain.detect(page.prints, widget.photo.size) != null ||
                  (traced.valves.isEmpty &&
                      LocalIsoChain.fragments(page.prints, widget.photo.size)
                          .isNotEmpty);
          _prints = LocalIsoTee.inspect(page.prints, widget.photo.size)?.prints ??
              (keepChainOrder ? page.prints : traced.orderedPrints);
          // A verified chain can start at the bottom of the sheet. Match
          // its numbered walk before suggesting which end has the bend.
          if (_prints.length > 1 && traced.segments.length == _prints.length &&
              _prints.indexed.every((entry) =>
                  entry.$2.box ==
                  traced.segments[_prints.length - 1 - entry.$1].print.box)) {
            _routeReversed = true;
          }
          _excluded = page.excluded;
          _strict = page.strict;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _failed = true;
          _strict = {};
        });
      }
    }
  }

  @override
  void dispose() {
    for (final c in [_drawing, _sheet, _revision]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<Rect?> _zoom([double? mm, Rect? pin, bool fixedRun = false]) {
    FocusScope.of(context).unfocus();
    final title = tr('Podgląd ISO', 'ISO preview');
    final witness = _witnesses[pin];
    final fixed = fixedRun || (witness != null && (witness.isOffset || witness.unread));
    final places = <Rect>{
      if (!fixed) ...?_lengths?[mm],
      if (pin != null) pin,
    }.toList();
    return Navigator.of(context).push(ownerBoundPageRoute<Rect>(
        builder: (_) => ScanPhotoComparison.photo(
            image: widget.photo.preview,
            title: title,
            dimensions: places,
            offlineWitnesses: _witnesses,
            allowPin: mm != null && !fixed,
            initialPlace: pin == null ? 0 : places.indexOf(pin),
            dimensionLabel: mm == null ? '' : '${localIsoNumber(mm)} mm')));
  }

  Future<void> _inspectUnlinked(double number, List<Rect> places) async {
    if (places.isEmpty) return;
    FocusScope.of(context).unfocus();
    final pin = await Navigator.of(context).push(ownerBoundPageRoute<Rect>(
      builder: (_) => ScanPhotoComparison.photo(
        image: widget.photo.preview,
        title: tr('Sprawdź liczbę', 'Check number'),
        dimensions: places,
        allowPin: true,
        dimensionLabel: localIsoNumber(number),
      ),
    ));
    if (pin == null ||
        !mounted ||
        !places.contains(pin) ||
        ModalRoute.of(context)?.isCurrent != true) {
      return;
    }
    await _edit(mm: number, pin: pin);
  }

  int? _placedIndex(Rect box) {
    final i = _runs.indexWhere((r) => r.pin == box);
    return i < 0 ? null : i;
  }

  Future<LocalIsoWitness?> _inspectOffset(LocalIsoWitness w) {
    FocusScope.of(context).unfocus();
    return Navigator.of(context).push(ownerBoundPageRoute<LocalIsoWitness>(
      builder: (_) => ScanPhotoComparison.photo(
        image: widget.photo.preview,
        title: tr('Skos z rzutów', 'Offset projections'),
        dimensions: [w.bounds],
        offlineWitnesses: {w.bounds: w},
        editOfflineOffset: true,
      ),
    ));
  }

  Future<bool> _checkUnits(OfflineIsoPrint p) async {
    if (!_includeNumbers && !_explicit(p)) {
      final allow = await showOwnerBoundDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
                scrollable: true,
                title:
                    Text(tr('Czy rysunek jest w mm?', 'Is the drawing in mm?')),
                content: Text(tr(
                    'Przy tej linii brakuje jednostki. Sprawdź ją w tabelce rysunku przed użyciem wymiarów.',
                    'The unit is missing on this line. Check the title block before using the dimensions.')),
                actions: [
                  TextButton(
                      key: const Key('iso-mm-cancel'),
                      onPressed: () => Navigator.pop(ctx, false),
                      child: Text(tr('Wróć', 'Back'))),
                  FilledButton(
                      key: const Key('iso-mm-confirm'),
                      onPressed: () => Navigator.pop(ctx, true),
                      child: Text(tr('Tak, w mm', 'Yes, in mm'))),
                ],
              ));
      if (!mounted ||
          allow != true ||
          ModalRoute.of(context)?.isCurrent != true) {
        return false;
      }
      setState(() => _includeNumbers = true);
    }
    return true;
  }

  LocalIsoChain? _applyEdits(LocalIsoChain? path) {
    if (path == null || _runs.isEmpty) return path;
    final edits = {
      for (final item in _runs)
        if (item.pin case final box?) box: item.run,
    };
    return edits.length == _runs.length ? path.withCheckedRuns(edits) : null;
  }

  LocalIsoRoute? _joinable() {
    if (_prints.length < 2 || _runs.length > _prints.length) return null;
    if (!_prints.any((p) => p.witness.isOffset)) {
      final tee = LocalIsoTee.inspect(_prints, widget.photo.size,
          startAt: _prints.first.box);
      return _applyEdits(tee ?? LocalIsoChain.detect(_prints, widget.photo.size));
    }
    const elbow = LocalIsoEnd.elbow45;
    final rows = [..._prints];
    final used = <int>{};
    for (final item in _runs) {
      final i = _prints.indexWhere((p) => p.box == item.pin);
      if (i < 0 ||
          !used.add(i) ||
          item.run.dn != _runs.first.run.dn ||
          item.run.start != (i == 0 ? LocalIsoEnd.open : elbow) ||
          item.run.end !=
              (i == _prints.length - 1 ? LocalIsoEnd.open : elbow)) {
        return null;
      }
      final p = rows[i];
      if (p.witness.isOffset && item.offset?.total != item.run.mm) return null;
      final witness = item.offset ??
          (p.witness.unread || p.readings.contains(item.run.mm)
              ? p.witness
              : LocalIsoWitness(
                  span: p.witness.span,
                  pipe: p.witness.pipe,
                  sourcePrint: p.witness.sourcePrint,
                  label: LocalIsoLabel.corrected));
      rows[i] = (box: p.box, witness: witness, readings: [item.run.mm]);
    }
    return LocalIsoOffset.detect(rows, widget.photo.size);
  }

  Future<void> _join(LocalIsoRoute route) async {
    FocusScope.of(context).unfocus();
    ScaffoldMessenger.of(context).removeCurrentSnackBar();
    final bare = route.prints.where((p) => !_explicit(p)).firstOrNull;
    if (bare != null && !await _checkUnits(bare)) return;
    if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
    final result = await Navigator.of(context).push(
        ownerBoundPageRoute<AiScanResult>(
            builder: (_) => LocalIsoOffsetScreen(
                route: route,
                gapMm: _projectGapMm,
                photo: widget.photo,
                initialDn: route is LocalIsoTee ? route.mainDn : _runs.firstOrNull?.run.dn,
                drawing: _drawing.text,
                sheet: _sheet.text,
                revision: _revision.text)));
    if (mounted &&
        result != null &&
        ModalRoute.of(context)?.isCurrent == true) {
      Navigator.pop(context, result);
    }
  }

  Future<void> _inspectBreak(IsoBreak gap) async {
    final photo = widget.photo;
    final crop = isoJunctionCrop(photo.bytes, gap.region);
    final reading = crop.then((bytes) async =>
        bytes == null ? null : await isoJunctionCandidate(bytes));
    final result = await showOwnerBoundBottomSheet<({IsoNearbyNumber? selected})>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(ctx).height * .92),
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Row(children: [
                Expanded(child: Text(tr('Między ${gap.first} a ${gap.next}',
                    'Between ${gap.first} and ${gap.next}'),
                    style: Theme.of(ctx).textTheme.titleLarge)),
                IconButton(icon: const Icon(Icons.close),
                    tooltip: MaterialLocalizations.of(ctx).closeButtonTooltip,
                    onPressed: () => Navigator.pop(ctx)),
              ]),
              FutureBuilder<IsoNearbyNumber?>(
                future: reading,
                builder: (_, state) {
                  final candidate = state.data;
                  final box = candidate?.box;
                  final done = state.connectionState == ConnectionState.done;
                  return Column(children: [
                    FutureBuilder<Uint8List?>(
                      future: crop,
                      builder: (_, snapshot) {
                        final bytes = snapshot.data;
                        if (bytes == null) return const SizedBox.shrink();
                        final header = ByteData.sublistView(bytes);
                        return ConstrainedBox(
                          constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(ctx).height * .42),
                          child: AspectRatio(
                            aspectRatio: header.getUint32(16) / header.getUint32(20),
                            child: InteractiveViewer(maxScale: 6, child: LayoutBuilder(
                              builder: (_, size) => Stack(fit: StackFit.expand, children: [
                                Image.memory(bytes, fit: BoxFit.fill),
                                if (box != null)
                                  Positioned.fromRect(
                                    rect: Rect.fromLTRB(box.left * size.maxWidth,
                                        box.top * size.maxHeight, box.right * size.maxWidth,
                                        box.bottom * size.maxHeight).inflate(5),
                                    child: DecoratedBox(decoration: BoxDecoration(
                                        border: Border.all(color: const Color(0xff1261bf), width: 2),
                                        borderRadius: BorderRadius.circular(5))),
                                  ),
                              ]),
                            )),
                          ),
                        );
                      },
                    ),
                    const SizedBox(height: 12),
                    Text(tr('Skaner nie potwierdził połączenia. Sprawdź obie strzałki i kształtki.',
                        'Connection unverified. Check both arrows and fittings.')),
                    const SizedBox(height: 12),
                    if (!done) const LinearProgressIndicator(),
                    if (candidate != null)
                      FilledButton.icon(
                        key: const Key('iso-break-use'),
                        icon: const Icon(Icons.straighten),
                        onPressed: () => Navigator.pop(ctx, (selected: candidate,)),
                        label: Text(tr('Sprawdź ${localIsoNumber(candidate.number)} mm',
                            'Review ${localIsoNumber(candidate.number)} mm')),
                      ),
                    TextButton(onPressed: () => Navigator.pop(ctx, (selected: null,)),
                        child: Text(tr('Wpisz wymiar ręcznie', 'Enter dimension manually'))),
                  ]);
                },
              ),
            ]),
          ),
        ),
      ),
    );
    if (!mounted || result == null || photo != widget.photo ||
        ModalRoute.of(context)?.isCurrent != true) {
      return;
    }
    final picked = result.selected;
    if (picked == null) return _edit();
    final r = picked.box;
    final rect = Rect.fromLTRB(
      (gap.region.left + r.left * gap.region.width) / photo.size.width,
      (gap.region.top + r.top * gap.region.height) / photo.size.height,
      (gap.region.left + r.right * gap.region.width) / photo.size.width,
      (gap.region.top + r.bottom * gap.region.height) / photo.size.height,
    );
    final used = _placedIndex(rect);
    if (used != null) return _edit(index: used);
    await _edit(mm: picked.number, pin: rect);
  }

  Future<void> _compare(OfflineIsoPrint p, int number) async {
    final used = _placedIndex(p.box);
    if (used != null) return _edit(index: used);
    if (!await _checkUnits(p) || !mounted) return;
    if (p.witness.isOffset) {
      final result = await _inspectOffset(p.witness);
      if (!mounted ||
          result == null ||
          result.total == null ||
          result.bounds != p.box ||
          ModalRoute.of(context)?.isCurrent != true) {
        return;
      }
      return _edit(mm: result.total, pin: p.box, offset: result);
    }
    FocusScope.of(context).unfocus();
    final selected =
        await Navigator.of(context).push(ownerBoundPageRoute<double>(
      builder: (_) => ScanPhotoComparison.photo(
        image: widget.photo.preview,
        title: tr('Wymiar $number', 'Dimension $number'),
        dimensions: [p.box],
        offlineWitnesses: {p.box: p.witness},
        offlineReadings: p.readings,
        enterOfflineLength: true,
      ),
    ));
    if (selected == null ||
        !mounted ||
        localIsoMm(localIsoNumber(selected)) != selected ||
        ModalRoute.of(context)?.isCurrent != true) {
      return;
    }
    await _edit(mm: selected, pin: p.box);
  }

  // The thumbnail is letterboxed. Use the same contained rectangle as
  // Image, and leave close or crowded locations to the numbered list.
  List<Rect> _photoOrder(List<OfflineIsoPrint> prints) => [
    for (final p in prints) p.box,
    if (prints.isNotEmpty)
      for (final r in _runs)
        if (r.pin != null && prints.every((p) => p.box != r.pin)) r.pin!,
  ];

  String _componentShortName(IsoRouteComponentKind k) => switch (k) {
        IsoRouteComponentKind.valve => tr('zawór', 'valve'),
        IsoRouteComponentKind.reducer => tr('redukcja', 'reducer'),
        IsoRouteComponentKind.flange => tr('kołnierz', 'flange'),
        IsoRouteComponentKind.tee => tr('trójnik', 'tee'),
        IsoRouteComponentKind.elbow45 => tr('45°', '45°'),
        _ => '',
      };

  Widget _markers(List<OfflineIsoPrint> prints, IsoTracedRoute route,
      List<IsoValveBodyLabel> valveBodies, bool separate) {
    final order = _photoOrder(prints);
    final bodyByValve = {
      for (final vb in valveBodies)
        if (vb.valveIndex != null) vb.valveIndex!: vb,
    };
    final components = <IsoSheetComponentMarker>[
      for (final (vi, v) in route.valves.indexed)
        IsoSheetComponentMarker(
          key: ValueKey('iso-valve-body-${vi + 1}'),
          at: v.midpoint,
          color: switch (v.kind) {
            IsoRouteComponentKind.reducer => const Color(0xff00838f),
            IsoRouteComponentKind.flange => const Color(0xff455a64),
            _ => const Color(0xffe65100),
          },
          diamond: true,
          onTap: bodyByValve[vi] == null
              ? null
              : () => _inspectValveBody(bodyByValve[vi]!),
          label: (separate && !_showBodies) || bodyByValve[vi] == null
              ? null
              : '${localIsoNumber(bodyByValve[vi]!.mm)} · ${_componentShortName(v.kind)}',
        ),
      for (final n in route.nodes)
        if (n.kind == IsoRouteComponentKind.tee)
          IsoSheetComponentMarker(
            at: n.position,
            color: const Color(0xff6a1b9a),
          )
        else if (n.kind == IsoRouteComponentKind.elbow45)
          IsoSheetComponentMarker(
            at: n.position,
            color: const Color(0xff00796b),
          )
        else if (n.kind == IsoRouteComponentKind.reducer)
          IsoSheetComponentMarker(
            at: n.position,
            color: const Color(0xff00838f),
            diamond: true,
          )
        else if (n.kind == IsoRouteComponentKind.flange)
          IsoSheetComponentMarker(
            at: n.position,
            color: const Color(0xff455a64),
            diamond: true,
          ),
    ];
    IsoSheetPin pin(int i, OfflineIsoPrint p) {
      final saved = _placedIndex(p.box);
      final reading = saved == null ? p.readings.singleOrNull : _runs[saved].run.mm;
      final unit = saved != null || _includeNumbers || _explicit(p) ? ' mm' : '';
      final prefix = p.witness.isOffset ? '≈' : '';
      final pipe = p.witness.pipe;
      return IsoSheetPin(
          ValueKey('iso-local-dot-${i + 1}'), i + 1,
          reading != null
              ? '$prefix${localIsoNumber(reading)}$unit'
              : p.readings.length > 1 ? tr('Wybierz', 'Choose') : '?',
          p.box.center, () => _compare(p, i + 1),
          uncertain: reading == null || p.witness.partial ||
              saved == null && p.witness.endsAtHeader,
          checked: saved != null,
          active: _activePin != null && _activePin == p.box,
          color: isoSegmentColor(i + 1),
          pipe: (a: pipe.a, b: pipe.b));
    }
    return IsoSheetLabels(
      photoSize: widget.photo.size,
      avoid: [for (final p in prints) p.box],
      components: components,
      componentsOnly: separate && _showBodies,
      pins: [
        for (final (i, p) in prints.indexed) pin(i, p),
        for (final (i, box) in order.indexed.skip(prints.length))
          if (_placedIndex(box) case final saved?)
            IsoSheetPin(ValueKey('iso-extra-${i + 1}'), i + 1,
                '${localIsoNumber(_runs[saved].run.mm)} mm', box.center,
                () => _edit(index: saved),
                checked: true,
                active: _activePin != null && _activePin == box,
                color: isoSegmentColor(i + 1)),
      ],
    );
  }

  Widget _layerSelector(int pipes, int bodies) => SegmentedButton<bool>(
        key: const Key('iso-sheet-layers'),
        expandedInsets: EdgeInsets.zero,
        showSelectedIcon: false,
        segments: [
          ButtonSegment(
              value: false,
              label: Text(tr('Rury ($pipes)', 'Pipes ($pipes)'),
                  key: const Key('iso-layer-pipes'))),
          ButtonSegment(
              value: true,
              label: Text(tr('Armatura ($bodies)', 'Fittings ($bodies)'),
                  key: const Key('iso-layer-bodies'))),
        ],
        selected: {_showBodies},
        onSelectionChanged: (value) => setState(() => _showBodies = value.single),
      );

  String _readSummaryText(int pipeCount, int valveCount) {
    final reviewed = _prints.where((p) => _placedIndex(p.box) != null).length;
    final isPl = tr('pl', 'en') == 'pl';
    if (isPl) {
      final pipeWord = pipeCount == 1
          ? 'rura'
          : (pipeCount % 10 >= 2 &&
                  pipeCount % 10 <= 4 &&
                  (pipeCount % 100 < 10 || pipeCount % 100 >= 20))
              ? 'rury'
              : 'rur';
      final valvePart = valveCount == 0
          ? ''
          : ' · $valveCount ${valveCount == 1 ? 'korpus zaworu' : (valveCount % 10 >= 2 && valveCount % 10 <= 4 && (valveCount % 100 < 10 || valveCount % 100 >= 20)) ? 'korpusy zaworów' : 'korpusów zaworów'}';
      final verifiedPart =
          reviewed == 0 ? '' : ' · $reviewed/$pipeCount sprawdz.';
      return 'Wykryto $pipeCount $pipeWord$valvePart$verifiedPart';
    }
    final pipeWord = pipeCount == 1 ? 'pipe' : 'pipes';
    final valvePart = valveCount == 0
        ? ''
        : ' · $valveCount valve ${valveCount == 1 ? 'body' : 'bodies'}';
    final verifiedPart =
        reviewed == 0 ? '' : ' · $reviewed/$pipeCount verified';
    return 'Detected $pipeCount $pipeWord$valvePart$verifiedPart';
  }

  Widget _printList(List<OfflineIsoPrint> prints, IsoTracedRoute route,
      List<IsoValveBodyLabel> valveBodies) {
    final segByBox = {for (final s in route.segments) s.print.box: s};
    final showBranches = route.branchCount > 1;
    final disputed = prints.indexWhere(
        (p) => p.readings.length > 1 && _placedIndex(p.box) == null);
    final colors = Theme.of(context).colorScheme;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      if (prints.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(bottom: 6),
          child: Container(
            key: const Key('local-iso-read-summary'),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(
              color: colors.surfaceContainerHighest.withValues(alpha: .65),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: colors.outlineVariant),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.straighten, size: 15, color: colors.primary),
                const SizedBox(width: 6),
                Flexible(
                  child: Text(
                    _readSummaryText(prints.length, valveBodies.length),
                    style: const TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      if (disputed >= 0)
        TextButton.icon(
          key: const Key('iso-next-disputed'),
          onPressed: () => _compare(prints[disputed], disputed + 1),
          icon: const Icon(Icons.image_search, size: 20),
          label: Text(tr('Porównaj odczyty rury ${disputed + 1}',
              'Compare readings for pipe ${disputed + 1}')),
        ),
      if (prints.isNotEmpty || _runs.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(bottom: 6),
          child: Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              FilledButton.tonalIcon(
                key: const Key('local-iso-verify-seq'),
                onPressed: () => _verifySequentially(),
                icon: const Icon(Icons.playlist_play, size: 18),
                label: Text(tr('Sprawdź po kolei', 'Verify 1→N')),
                style: FilledButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                ),
              ),
              if (prints.length >= 2)
                OutlinedButton.icon(
                  key: const Key('local-iso-flip-route'),
                  onPressed: _flipRoute,
                  icon: const Icon(Icons.swap_horiz, size: 16),
                  label: Text(tr('Odwróć trasę', 'Flip route')),
                  style: OutlinedButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding:
                        const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  ),
                ),
            ],
          ),
        ),
      Wrap(spacing: 8, runSpacing: 4, children: [
        for (final (i, p) in prints.indexed)
          _printChip(p, i + 1, traced: segByBox[p.box], showBranch: showBranches),
      ]),
      if (valveBodies.isNotEmpty) ...[
        const SizedBox(height: 6),
        Wrap(
          key: const Key('iso-valve-body-summary'),
          spacing: 6,
          runSpacing: 4,
          children: [
            for (final (vi, vb) in valveBodies.indexed)
              Builder(builder: (_) {
                final promoted = _placedIndex(vb.box) != null;
                return ActionChip(
                  key: Key('local-iso-valve-body-$vi'),
                  visualDensity: VisualDensity.compact,
                  avatar: Icon(
                    promoted ? Icons.check : Icons.change_history,
                    size: 14,
                    color: promoted
                        ? const Color(0xff2e7d32)
                        : const Color(0xffe65100),
                  ),
                  label: Text(
                    '${localIsoNumber(vb.mm)} mm · ${_componentShortName(vb.kind)} (${promoted ? tr("dodano", "added") : tr("nie rura", "non-pipe")})',
                    style: const TextStyle(fontSize: 12),
                  ),
                  onPressed: () => _inspectValveBody(vb),
                );
              }),
          ],
        ),
      ],
      const SizedBox(height: 10),
    ]);
  }

  Widget _printChip(
    OfflineIsoPrint p,
    int number, {
    IsoTracedSegment? traced,
    bool showBranch = false,
  }) {
    final i = _placedIndex(p.box);
    final text = i == null
        ? p.readings.map(localIsoNumber).join(' / ')
        : localIsoNumber(_runs[i].run.mm);
    final unit = i != null || _includeNumbers || _explicit(p) ? ' mm' : '';
    final isPl = tr('pl', 'en') == 'pl';
    final branchSuffix = showBranch && traced != null
        ? ' · ${traced.branchLabel(polish: isPl)}'
        : '';
    final isActive = _activePin != null && _activePin == p.box;
    return ActionChip(
      key: ValueKey('iso-local-print-$number'),
      side: isActive
          ? BorderSide(color: isoSegmentColor(number), width: 2.0)
          : null,
      avatar: CircleAvatar(
          radius: 10,
          backgroundColor: isoSegmentColor(number),
          child: Icon(
              i != null
                  ? Icons.check
                  : p.witness.unread
                      ? Icons.edit_outlined
                      : p.readings.length > 1
                          ? Icons.compare_arrows
                          : Icons.straighten,
              size: 12,
              color: Colors.white)),
      label: Text(p.witness.partial && text.isEmpty
          ? tr('$number · Sprawdź cyfry$branchSuffix',
              '$number · Check digits$branchSuffix')
          : p.witness.unread && text.isEmpty
          ? tr('$number · Wpisz wymiar$branchSuffix',
              '$number · Enter length$branchSuffix')
          : p.witness.isOffset && text.isEmpty
              ? tr('$number · Uzupełnij rzut$branchSuffix',
                  '$number · Add missing leg$branchSuffix')
              : p.witness.isOffset
                  ? tr('$number · Skos ≈ $text$unit$branchSuffix',
                      '$number · Offset ≈ $text$unit$branchSuffix')
                  : p.witness.endsAtHeader && i == null
                      ? tr('$number · $text$unit · Sprawdź trójnik',
                          '$number · $text$unit · Check tee')
                      : '$number · $text$unit$branchSuffix'),
      onPressed: () => _compare(p, number),
    );
  }

  Future<void> _inspectValveBody(IsoValveBodyLabel vb) async {
    final used = _placedIndex(vb.box);
    if (used != null) return _edit(index: used);
    final promote = await showOwnerBoundDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        title: Text(
          '${localIsoNumber(vb.mm)} mm · ${_componentShortName(vb.kind)}',
        ),
        content: Text(tr(
          'Skaner rozpoznał tu armaturę między rurami. Ten wymiar został wykluczony z listy cięć CUT.\n\nSprawdź na rysunku, czy to rzeczywiście odcinek rury, zanim go dodasz.',
          'The scanner detected a fitting between pipes and excluded this length from the cut list.\n\nCheck the drawing to confirm it is a pipe before adding it.',
        )),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(tr('Zamknij', 'Close')),
          ),
          FilledButton.icon(
            key: const Key('local-iso-promote-valve'),
            onPressed: () => Navigator.pop(ctx, true),
            icon: const Icon(Icons.add, size: 16),
            label: Text(tr('Dodaj jako odcinek rury', 'Add as pipe run')),
          ),
        ],
      ),
    );
    if (promote == true && mounted) {
      await _edit(mm: vb.mm, pin: vb.box);
    }
  }

  Future<void> _verifySequentially({int startAt = 0}) async {
    if (_prints.isEmpty) {
      if (_runs.isEmpty) return;
      await _edit(index: startAt.clamp(0, _runs.length - 1));
      return;
    }
    final route = _tracedRoute(_prints);
    final segByBox = {for (final s in route.segments) s.print.box: s};
    final pending = _prints.indexWhere((p) => _placedIndex(p.box) == null);
    var step = (pending >= 0 ? pending : startAt).clamp(0, _prints.length - 1);
    while (mounted && step >= 0 && step < _prints.length) {
      final p = _prints[step];
      final existingIdx = _placedIndex(p.box);
      if (existingIdx == null && !await _checkUnits(p)) break;
      if (!mounted) return;
      final seg = segByBox[p.box];
      final prior = step == 0 ? null : _placedIndex(_prints[step - 1].box);
      final previous = step == 0 ? null : segByBox[_prints[step - 1].box];
      final linked = previous != null && seg != null &&
          previous.branchIndex == seg.branchIndex &&
          (previous.to - seg.from).distance < .032 &&
          previous.endComponent != IsoRouteComponentKind.open &&
          previous.endComponent != IsoRouteComponentKind.reducer;
      final targetPin = p.box;
      setState(() => _activePin = targetPin);
      final result = await showOwnerBoundDialog<_RunDialogResult>(
        context: context,
        barrierDismissible: false,
        builder: (_) => _RunDialog(
          // Identical lengths can occur more than once. Keep the photo
          // and any correction attached to this particular span.
          zoom: (mm, pin) => _zoom(mm, pin, true),
          review: p,
          reviewPhoto: widget.photo,
          atHeader: (box) => _witnesses[box]?.endsAtHeader == true,
          isPipe: (box) =>
              _prints.any((item) => item.box == box && !item.witness.isOffset),
          inspectOffset: _inspectOffset,
          source: existingIdx == null
              ? (p.witness.isOffset ? p.witness : null)
              : _runs[existingIdx].offset,
          lastDn: existingIdx == null && _runs.isNotEmpty && !linked
              ? _runs.last.run.dn
              : null,
          initialDn: existingIdx == null && prior != null && linked
              ? _runs[prior].run.dn
              : null,
          suggestion: existingIdx == null && !p.witness.isOffset ? seg : null,
          locations: (value) => _lengths?[value]?.length,
          mm: existingIdx == null ? p.readings.singleOrNull : null,
          pin: targetPin,
          // The paper can be rotated. A stroke on the screen gives the
          // walking order, not a compass heading or an elevation.
          direction: existingIdx == null ? null : _runs[existingIdx].direction,
          mode: existingIdx == null
              ? LocalIsoDimensionMode.axis
              : _runs[existingIdx].mode,
          gapMm: _projectGapMm,
          hasOtherRuns: _runs.length > (existingIdx == null ? 0 : 1),
          stepIndex: step,
          stepCount: _prints.length,
          canPrev: step > 0,
          canNext: step < _prints.length - 1,
          allowDelete: existingIdx != null,
          run: existingIdx == null ? null : _runs[existingIdx].run,
        ),
      );
      if (!mounted) return;
      if (result == null) break;
      if (result.action == _RunDialogAction.delete) {
        if (existingIdx != null && existingIdx < _runs.length) {
          setState(() => _runs.removeAt(existingIdx));
        }
        break;
      }
      if (result.placed case final placed?) {
        setState(() {
          _projectGapMm = result.gapMm;
          if (existingIdx == null) {
            _showAll = false;
            _insertRun(placed);
          } else {
            _runs[existingIdx] = placed;
          }
        });
      }
      if ((result.action == _RunDialogAction.saveAndNext ||
              result.action == _RunDialogAction.skip) &&
          step + 1 < _prints.length) {
        step++;
        continue;
      }
      if (result.action == _RunDialogAction.prev && step > 0) {
        step--;
        continue;
      }
      break;
    }
    if (mounted) {
      setState(() => _activePin = null);
    }
  }

  Future<void> _edit(
      {double? mm, int? index, Rect? pin, LocalIsoWitness? offset}) async {
    var currentIndex = index;
    while (mounted) {
      final idx = currentIndex;
      final existing = idx != null && idx < _runs.length ? _runs[idx] : null;
      final targetPin = existing != null ? existing.pin : pin;
      final photoIndex = _prints.indexWhere((p) => p.box == targetPin);
      final countSaved = existing != null && _runs.length > 1;
      final segment = existing == null && targetPin != null && _prints.isNotEmpty
          ? _tracedRoute(_prints).segments
              .where((s) => s.print.box == targetPin)
              .singleOrNull
          : null;
      setState(() => _activePin = targetPin);
      final result = await showOwnerBoundDialog<_RunDialogResult>(
          context: context,
          barrierDismissible: false,
          builder: (_) => _RunDialog(
              zoom: _zoom,
              atHeader: (box) => _witnesses[box]?.endsAtHeader == true,
              isPipe: (box) =>
                  _prints.any((p) => p.box == box && !p.witness.isOffset),
              inspectOffset: _inspectOffset,
              source: existing != null ? existing.offset : offset,
              lastDn:
                  existing == null && _runs.isNotEmpty ? _runs.last.run.dn : null,
              locations: (value) => _lengths?[value]?.length,
              mm: existing != null ? null : mm,
              pin: targetPin,
              direction: existing?.direction,
              suggestion: offset == null ? segment : null,
              mode: existing != null
                  ? existing.mode
                  : LocalIsoDimensionMode.axis,
              gapMm: _projectGapMm,
              hasOtherRuns: _runs.length > (existing == null ? 0 : 1),
              stepIndex: photoIndex >= 0 ? photoIndex : (countSaved ? idx : null),
              stepCount: photoIndex >= 0 ? _prints.length : (countSaved ? _runs.length : null),
              canPrev: existing != null && idx! > 0,
              canNext: existing != null && idx! < _runs.length - 1,
              allowDelete: existing != null,
              run: existing?.run));
      if (!mounted) return;
      if (result == null) break;
      if (result.action == _RunDialogAction.delete) {
        if (existing != null && idx != null) {
          setState(() => _runs.removeAt(idx));
        }
        break;
      }
      if (result.placed case final value?) {
        setState(() {
          _projectGapMm = result.gapMm;
          if (existing == null || idx == null) {
            _showAll = false;
            _latestIndex = _insertRun(value);
            WidgetsBinding.instance.addPostFrameCallback((_) {
              final row = _latest.currentContext;
              if (mounted && row != null) {
                Scrollable.ensureVisible(row,
                    alignmentPolicy:
                        ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
                    duration: const Duration(milliseconds: 220));
              }
            });
          } else {
            _runs[idx] = value;
          }
        });
      }
      if (existing != null &&
          idx != null &&
          result.action == _RunDialogAction.saveAndNext &&
          idx + 1 < _runs.length) {
        currentIndex = idx + 1;
        continue;
      }
      if (existing != null &&
          idx != null &&
          result.action == _RunDialogAction.prev &&
          idx > 0) {
        currentIndex = idx - 1;
        continue;
      }
      break;
    }
    if (mounted) {
      setState(() => _activePin = null);
    }
  }

  Future<void> _discard() async {
    if (_leaving) return;
    _leaving = true;
    final leave = await _confirmDiscard(context, run: false);
    _leaving = false;
    if (mounted && leave == true) Navigator.pop(context);
  }

  bool _saving = false;
  Future<void> _save() async {
    if (_runs.isEmpty ||
        _saving ||
        _leaving ||
        ModalRoute.of(context)?.isCurrent != true) {
      return;
    }
    final pins = {
      for (final (i, placed) in _runs.indexed)
        if (placed.pin case final box?) i: box
    };
    final places = {for (final p in _prints) p.box: p};
    LocalIsoWitness? source(int i, Rect box) {
      final placed = _runs[i];
      if (placed.offset != null) return placed.offset;
      final print = places[box];
      if (print == null) return null;
      final w = print.witness;
      if (w.unread || w.isOffset || print.readings.contains(placed.run.mm)) {
        return w;
      }
      return LocalIsoWitness(
          span: w.span, pipe: w.pipe, label: LocalIsoLabel.corrected);
    }

    String? digest;
    if (pins.isNotEmpty) {
      setState(() => _saving = true);
      try {
        digest = await widget.photo.fingerprint;
      } catch (_) {
        if (mounted && ModalRoute.of(context)?.isCurrent == true) {
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(
              content: Text(tr(
                  'Nie udało się sprawdzić zdjęcia. Spróbuj ponownie.',
                  'Could not verify the photo. Try again.'))));
        }
        return;
      } finally {
        if (mounted) setState(() => _saving = false);
      }
      if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
    }
    Navigator.pop(
        context,
        localIsoDraft([for (final item in _runs) item.run],
            pins: pins,
            gapMm: _projectGapMm,
            photoOrder: _photoOrder(_prints),
            witnesses: {
              for (final entry in pins.entries)
                if (source(entry.key, entry.value) case final w?) entry.key: w,
            },
            directions: {
              for (final (i, item) in _runs.indexed)
                if (item.direction != null && item.direction!.isNotEmpty)
                  i: item.direction!,
            },
            dimensionModes: {
              for (final (i, item) in _runs.indexed) i: item.mode,
            },
            photoHash: digest,
            drawing: _drawing.text,
            sheet: _sheet.text,
            revision: _revision.text));
  }

  @override
  Widget build(BuildContext context) {
    if (_saving) {
      return const PopScope(
          canPop: false,
          child: Scaffold(body: Center(child: CircularProgressIndicator())));
    }
    final theme = Theme.of(context);
    final prints = _prints;
    final traced = _tracedRoute(prints);
    final bodies = matchValveBodyDimensions(traced, _all ?? const {}, prints);
    final separate = bodies.isNotEmpty && (prints.length >= 6 || bodies.length > 1);
    final detailed = prints.any((p) => p.witness.sourcePrint != null);
    // The automatic route builder takes centre-line dimensions only.
    // Reusing a face length as CL would deduct the fitting a second time.
    final hasFaces = _runs.any((r) => r.mode == LocalIsoDimensionMode.face);
    final route = hasFaces ? null : _joinable();
    final fragments = !hasFaces && route == null
        ? LocalIsoChain.fragments(prints, widget.photo.size)
            .map(_applyEdits).whereType<LocalIsoChain>().toList()
        : const <LocalIsoChain>[];
    // A user may start on pipe 4. The row still refers to the same photo
    // location even if it is the first entry, or a previous entry is removed.
    final numbers = {for (final (i, box) in _photoOrder(prints).indexed) box: i + 1};
    final placedNumbers = _runs.map((r) => numbers[r.pin]).whereType<int>().toSet();
    var nextNumber = numbers.length;
    final rowNumbers = [for (final r in _runs) numbers[r.pin] ?? ++nextNumber];
    final selected = placedNumbers.length == _runs.length &&
        placedNumbers.length < numbers.length;
    String runTitle(int i, _PlacedRun placed) {
      final number = numbers[placed.pin];
      final prefix = number != null
          ? tr('Rura $number · ', 'Pipe $number · ')
          : prints.isEmpty ? '${i + 1}. ' : '';
      return '$prefix${localIsoNumber(placed.run.mm)} mm · DN ${placed.run.dn}';
    }

    final lengths = _lengths;
    // A millimetre drawing can still contain item numbers and callouts.
    // Keep unitless OCR without a corresponding span out of the pipe list.
    final unlinked = <double, List<Rect>>{};
    final values = lengths?.keys.where((mm) {
      final linked = prints.where((p) => p.readings.contains(mm));
      final other = lengths[mm]!
          .where((r) => !linked.any((p) => p.box == r));
      if (linked.isNotEmpty && other.isEmpty) return false;
      if (prints.isNotEmpty && _includeNumbers &&
          !other.any((box) => _strict?[mm]?.contains(box) == true)) {
        // With no position and no printed unit there is no evidence to
        // inspect. Manual entry remains available for a missed dimension.
        if (other.isEmpty) return _strict?.containsKey(mm) == true;
        unlinked[mm] = other.toSet().toList();
        return false;
      }
      return true;
    }).toList();
    final dirty = _runs.isNotEmpty ||
        [_drawing, _sheet, _revision].any((c) => c.text.isNotEmpty);
    return PopScope<AiScanResult>(
        canPop: !dirty,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) _discard();
        },
        child: ScaffoldMessenger(
            child: Scaffold(
                appBar: workshopAppBar(context,
                    title: Text(tr('Wymiary offline', 'Offline dimensions')),
                    actions: [
                      IconButton(
                          key: const Key('iso-zoom-sheet'),
                          tooltip: tr('Powiększ zdjęcie ISO', 'Zoom ISO photo'),
                          onPressed: _zoom,
                          icon: const Icon(Icons.zoom_in)),
                    ]),
                bottomNavigationBar: _runs.isEmpty ||
                        MediaQuery.viewInsetsOf(context).bottom > 0
                    ? null
                    : SafeArea(
                        top: false,
                        child: Padding(
                            padding: const EdgeInsets.fromLTRB(16, 6, 16, 10),
                            child: Center(
                                heightFactor: 1,
                                child: ConstrainedBox(
                                    constraints:
                                        const BoxConstraints(maxWidth: 620),
                                    child: SizedBox(
                                        width: double.infinity,
                                        child: FilledButton.icon(
                                            key: const Key('local-save'),
                                            onPressed: _save,
                                            icon:
                                                const Icon(Icons.save_outlined),
                                            label: Text(
                                                selected
                                                    ? tr('Zapisz wybrane (${_runs.length} z ${numbers.length})',
                                                        'Save selected (${_runs.length} of ${numbers.length})')
                                                    : tr('Zapisz szkic ze zdjęciem',
                                                        'Save draft with photo'),
                                                textAlign: TextAlign.center))))))),
                body: SafeArea(
                    child: Align(
                        alignment: Alignment.topCenter,
                        child: ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 700),
                            child: SingleChildScrollView(
                                padding: const EdgeInsets.fromLTRB(16, 10, 16, 24),
                                child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                                  Material(
                                      color: theme
                                          .colorScheme.surfaceContainerHighest,
                                      clipBehavior: Clip.antiAlias,
                                      borderRadius: BorderRadius.circular(14),
                                      child: InkWell(
                                          onTap: _zoom,
                                          child: Stack(
                                              children: [
                                                SizedBox(
                                                    height: (MediaQuery.sizeOf(
                                                                    context)
                                                                .height *
                                                            .26)
                                                        .clamp(
                                                            MediaQuery.orientationOf(
                                                                        context) ==
                                                                    Orientation
                                                                        .portrait
                                                                ? (prints.length > 10 ? 364 : prints.length >= 8 ? 320 : 204)
                                                                : 118,
                                                            prints.length > 10 ? 364 : prints.length >= 8 ? 320 : 265)
                                                        .toDouble(),
                                                    width: double.infinity,
                                                    child: Image(
                                                        image: widget
                                                            .photo.preview,
                                                        fit: BoxFit.contain,
                                                        semanticLabel: tr(
                                                            'Powiększ zdjęcie ISO',
                                                            'Zoom ISO photo'))),
                                                if (prints.isNotEmpty)
                                                  Positioned.fill(
                                                      child: _markers(prints, traced, bodies, separate)),
                                              ]))),
                                  if (separate)
                                    Padding(
                                      padding: const EdgeInsets.only(top: 8),
                                      child: _layerSelector(prints.length, bodies.length),
                                    ),
                                  const SizedBox(height: 12),
                                  if (separate && _showBodies)
                                    Text(tr(
                                        'Dotknij etykiety, aby sprawdzić długość zabudowy. W zakładce „Rury” widać wymiary ISO.',
                                        'Tap a label to check the fitting length. Select Pipes to see the ISO dimensions.'))
                                  else ...[
                                    Text(
                                        prints.isEmpty
                                            ? tr('Wybierz wymiar ISO',
                                                'Choose an ISO dimension')
                                            : tr(
                                                detailed ? 'Wykryte odcinki (${prints.length})' : 'Odcinki na rysunku (${prints.length})',
                                                detailed ? 'Detected runs (${prints.length})' : 'Runs on the drawing (${prints.length})'),
                                        style: theme.textTheme.titleLarge),
                                    const SizedBox(height: 4),
                                    Text(prints.isEmpty
                                        ? tr(
                                            'Wybierz długość jednej rury. Pomiń sumy i rzuty.',
                                            'Choose one pipe length. Skip totals and projections.')
                                        : prints.any((p) => p.witness.partial &&
                                                _placedIndex(p.box) == null)
                                        ? tr('Dotknij numeru, żeby sprawdzić cyfry i oba końce wymiaru.',
                                            'Tap a number to check the digits and both ends of the dimension.')
                                        : prints.any((p) => p.witness.unread &&
                                                _placedIndex(p.box) == null)
                                        ? tr(
                                            'Kwadrat oznacza brak wymiaru. Dotknij numeru, żeby zobaczyć oba końce.',
                                            'A square marks a missing length. Tap a number to see both ends.')
                                        : detailed
                                        ? tr(
                                            'Dotknij numeru, żeby sprawdzić oba końce. Brakujące odcinki możesz dodać ręcznie.',
                                            'Tap a number to check both ends. You can add missing runs manually.')
                                        : tr(
                                            'Dotknij numeru lub wymiaru, żeby zobaczyć oba końce.',
                                            'Tap a number or dimension to see both ends.')),
                                  ],
                                  const SizedBox(height: 6),
                                  if (_hasPlain)
                                    CheckboxListTile(
                                      contentPadding: EdgeInsets.zero,
                                      controlAffinity:
                                          ListTileControlAffinity.leading,
                                      key: const Key('iso-include-plain'),
                                      title: Text(tr('Rysunek jest w mm',
                                          'Drawing is in mm')),
                                      subtitle: prints.isEmpty
                                          ? Text(tr(
                                              'Pokaż też liczby bez jednostki.',
                                              'Include numbers without units.'))
                                          : null,
                                      value: _includeNumbers,
                                      onChanged: (enabled) => setState(() {
                                        _includeNumbers = enabled == true;
                                        _showUnlinked = false;
                                        _showAll = false;
                                      }),
                                    ),
                                  if (prints.isNotEmpty) ...[
                                    _printList(prints, traced, bodies),
                                    if (route == null && detailed && _includeNumbers)
                                      for (final gap in isoBreaks(prints, widget.photo.size))
                                        OutlinedButton.icon(
                                          key: ValueKey('iso-break-${gap.first}-${gap.next}'),
                                          icon: const Icon(Icons.image_search),
                                          onPressed: () => _inspectBreak(gap),
                                          label: Text(tr('Sprawdź między ${gap.first} a ${gap.next}',
                                              'Check between ${gap.first} and ${gap.next}')),
                                        ),
                                    if (hasFaces && prints.length > 1)
                                      Padding(
                                        key: const Key('local-face-route-note'),
                                        padding: const EdgeInsets.symmetric(vertical: 8),
                                        child: Text(tr(
                                            'Łączenie w 3D wymaga wymiarów do osi. Odcinki do lica możesz zapisać osobno bez ponownego odjęcia kształtek.',
                                            'Joining in 3D requires centre dimensions. Save face lengths separately to avoid deducting fittings twice.')),
                                      ),
                                    if (route != null)
                                      FilledButton.tonalIcon(
                                          key: const Key('local-join-offset'),
                                          onPressed: () => _join(route),
                                          icon: const Icon(Icons.view_in_ar),
                                          label: Text(route is LocalIsoTee
                                              ? route.bends > 0 ? tr('Trasa z trójnikiem w 3D', 'Route with tee in 3D')
                                                  : tr('Sprawdź trójnik w 3D', 'Check tee in 3D')
                                              : route is LocalIsoChain
                                              ? tr('Połącz rury w 3D',
                                                  'Join pipes in 3D')
                                              : tr('Połącz etaż w 3D',
                                                  'Join offset in 3D'))),
                                    if (fragments.isNotEmpty) ...[
                                      const SizedBox(height: 8),
                                      Text(tr('Połączone odcinki', 'Connected runs'),
                                          style: theme.textTheme.titleMedium),
                                      Text(tr('Wybierz fragment do 3D. Pozostałe odcinki zostaną poza szkicem.',
                                          'Choose a section for 3D. Other runs stay out of this sketch.')),
                                      for (final (i, section) in fragments.indexed)
                                        FilledButton.tonalIcon(
                                            key: ValueKey('local-chain-$i'),
                                            onPressed: () => _join(section),
                                            icon: const Icon(Icons.view_in_ar),
                                            label: Text("${tr('Rury', 'Pipes')}  ${section.numbers.join(' · ')}")),
                                    ],
                                    if (values?.isNotEmpty == true)
                                      Text(
                                          tr('Pozostałe liczby',
                                              'Other numbers'),
                                          style: theme.textTheme.titleMedium),
                                  ],
                                  if (values == null) ...[
                                    LinearProgressIndicator(
                                        value: _passes > 0 && _passes < _total
                                            ? _passes / _total
                                            : null),
                                    const SizedBox(height: 6),
                                    Text(switch (_passes) {
                                      0 => tr('Szukam wymiarów w mm…',
                                          'Looking for dimensions in mm…'),
                                      _total => tr('Porównuję odczyty…',
                                          'Comparing readings…'),
                                      _ => tr(
                                          'Odczyt wymiarów · $_passes z $_total',
                                          'Reading dimensions · $_passes of $_total')
                                    })
                                  ] else if (values.isEmpty &&
                                      prints.isEmpty &&
                                      !(_hasPlain && !_includeNumbers))
                                    Text(_failed
                                        ? tr(
                                            'Odczyt niedostępny. Przepisz wymiar z rysunku.',
                                            'Reader unavailable. Enter a dimension from the drawing.')
                                        : tr(
                                            'Brak czytelnych wartości z oznaczeniem mm. Wpisz wymiar ręcznie.',
                                            'No readable values marked mm. Enter a dimension manually.'))
                                  else
                                    Wrap(spacing: 8, runSpacing: 4, children: [
                                      for (final v
                                          in _showAll ? values : values.take(6))
                                        ActionChip(
                                            avatar: lengths![v]!.length > 1
                                                ? const Icon(Icons.filter_none,
                                                    size: 17)
                                                : const Icon(Icons.add,
                                                    size: 17),
                                            tooltip: lengths[v]!.length > 1
                                                ? tr(
                                                    'Porównaj miejsca na zdjęciu lupą',
                                                    'Use the magnifier to compare locations')
                                                : null,
                                            label:
                                                Text('${localIsoNumber(v)} mm'),
                                            onPressed: () => _edit(mm: v)),
                                      if (values.length > 6)
                                        ActionChip(
                                            label: Text(_showAll
                                                ? tr('Zwiń', 'Show less')
                                                : tr(
                                                    'Wszystkie (${values.length})',
                                                    'All (${values.length})')),
                                            onPressed: () => setState(
                                                () => _showAll = !_showAll)),
                                    ]),
                                  if (unlinked.isNotEmpty) ...[
                                    TextButton.icon(
                                      key: const Key('iso-unlinked'),
                                      icon: Icon(_showUnlinked
                                          ? Icons.expand_less
                                          : Icons.expand_more),
                                      label: Text(tr(
                                          'Liczby bez linii (${unlinked.length})',
                                          'Numbers without lines (${unlinked.length})')),
                                      onPressed: () => setState(() =>
                                          _showUnlinked = !_showUnlinked),
                                    ),
                                    if (_showUnlinked) ...[
                                      Text(tr(
                                          'To mogą być numery części. Przed użyciem sprawdź wymiar na zdjęciu.',
                                          'These could be part numbers. Check the dimension on the photo before using it.')),
                                      Wrap(spacing: 8, runSpacing: 4, children: [
                                        for (final v in unlinked.keys)
                                          ActionChip(
                                              avatar: const Icon(Icons.search, size: 17),
                                              label: Text(localIsoNumber(v)),
                                              onPressed: () =>
                                                  _inspectUnlinked(v, unlinked[v]!)),
                                      ]),
                                    ],
                                  ],
                                  Align(
                                      alignment: Alignment.centerLeft,
                                      child: TextButton.icon(
                                          key: const Key('local-manual'),
                                          onPressed: () => _edit(),
                                          icon: const Icon(Icons.edit_outlined),
                                          label: Text(tr('Wpisz wymiar',
                                              'Enter a dimension')))),
                                  if (_runs.isNotEmpty) ...[
                                    const Divider(),
                                    Text(
                                        tr('Odcinki (${_runs.length})',
                                            'Runs (${_runs.length})'),
                                        style: theme.textTheme.titleMedium),
                                    for (final (i, placed) in _runs.indexed)
                                      Builder(
                                          key: i == _latestIndex
                                              ? _latest
                                              : null,
                                          builder: (itemContext) => ListTile(
                                              contentPadding: EdgeInsets.zero,
                                              leading: CircleAvatar(
                                                radius: 13,
                                                backgroundColor: isoSegmentColor(
                                                    rowNumbers[i]),
                                                child: Text(
                                                  '${rowNumbers[i]}',
                                                  style: const TextStyle(
                                                      color: Colors.white,
                                                      fontSize: 12,
                                                      fontWeight: FontWeight.w700),
                                                ),
                                              ),
                                              title: Text(runTitle(i, placed)),
                                              subtitle: Text(() {
                                                final isPl = tr('pl', 'en') == 'pl';
                                                final breakdown = calculateLocalIsoCut(
                                                  isoMm: placed.run.mm,
                                                  dn: placed.run.dn,
                                                  start: placed.run.start,
                                                  end: placed.run.end,
                                                  mode: placed.mode,
                                                  gapMm: _projectGapMm,
                                                );
                                                final cutLine = breakdown.cutMm != null
                                                    ? '\n${formatLocalIsoCutBreakdown(breakdown, polish: isPl)}'
                                                    : '';
                                                return '${tr("Początek", "Start")} · ${_endName(context, placed.run.start)}\n'
                                                    '${tr("Koniec", "End")} · ${_endName(context, placed.run.end)}'
                                                    '${placed.direction == null ? "" : "\n${tr("Kierunek", "Direction")} · ${_directionName(context, placed.direction)}"}'
                                                    '$cutLine'
                                                    '${placed.pin == null ? "" : "\n${tr("Przypięto na zdjęciu", "Pinned on photo")}"}';
                                              }()),
                                              onTap: () => _edit(index: i),
                                              trailing: IconButton(
                                                  tooltip: tr('Usuń odcinek',
                                                      'Remove run'),
                                                  icon: const Icon(Icons
                                                      .remove_circle_outline),
                                                  onPressed: () {
                                                    setState(() =>
                                                        _runs.removeAt(i));
                                                    ScaffoldMessenger.of(
                                                        itemContext)
                                                      ..removeCurrentSnackBar()
                                                      ..showSnackBar(SnackBar(
                                                          content: Text(tr(
                                                              'Usunięto odcinek',
                                                              'Run removed')),
                                                          action:
                                                              SnackBarAction(
                                                                  label: tr(
                                                                      'Cofnij',
                                                                      'Undo'),
                                                                  onPressed:
                                                                      () {
                                                                    if (mounted) {
                                                                      if (placed.pin != null && _placedIndex(placed.pin!) != null) return;
                                                                      setState(() => _insertRun(placed, restoreAt: i));
                                                                    }
                                                                  })));
                                                  }))),
                                    Builder(builder: (summaryContext) {
                                      final isPl = tr('pl', 'en') == 'pl';
                                      final route = prints.isEmpty
                                          ? null
                                          : traced;
                                      final segByBox = route == null
                                          ? const <Rect, IsoTracedSegment>{}
                                          : {
                                              for (final s in route.segments)
                                                s.print.box: s
                                            };
                                      final valveBodies = route == null
                                          ? const []
                                          : matchValveBodyDimensions(
                                              route,
                                              _all ?? const {},
                                              prints,
                                            );
                                      final summaryItems =
                                          <LocalIsoCutSummaryItem>[
                                        for (final (i, placed) in _runs.indexed)
                                          (
                                            number:
                                                rowNumbers[i],
                                            branch: (placed.pin != null
                                                    ? segByBox[placed.pin]
                                                        ?.branchLabel(
                                                            polish: isPl)
                                                    : null) ??
                                                (isPl ? 'Główna' : 'Main'),
                                            breakdown: calculateLocalIsoCut(
                                              isoMm: placed.run.mm,
                                              dn: placed.run.dn,
                                              start: placed.run.start,
                                              end: placed.run.end,
                                              mode: placed.mode,
                                              gapMm: _projectGapMm,
                                            ),
                                            direction: placed.direction,
                                          ),
                                      ];
                                      final summaryText =
                                          formatLocalIsoCutListSummary(
                                        summaryItems,
                                        excludedValveBodyMms: [
                                          for (final vb in valveBodies) vb.mm,
                                        ],
                                        drawingNumber: _drawing.text,
                                        polish: isPl,
                                      );
                                      var totalCutMm = 0.0;
                                      for (final item in summaryItems) {
                                        final c = item.breakdown.cutMm;
                                        if (c != null && c > 0) {
                                          totalCutMm += c;
                                        }
                                      }
                                      return Card(
                                        key: const Key(
                                            'local-iso-cut-summary-card'),
                                        margin: const EdgeInsets.symmetric(
                                            vertical: 8),
                                        child: ExpansionTile(
                                          tilePadding:
                                              const EdgeInsets.symmetric(
                                                  horizontal: 12),
                                          childrenPadding:
                                              const EdgeInsets.fromLTRB(
                                                  12, 0, 12, 12),
                                          title: Text(
                                            tr(
                                              'Lista cięć (CUT) · ${localIsoNumber(totalCutMm)}\u00a0mm',
                                              'Cut list (CUT) · ${localIsoNumber(totalCutMm)}\u00a0mm',
                                            ),
                                            style: theme.textTheme.titleSmall,
                                          ),
                                          leading: IconButton(
                                            key: const Key(
                                                'local-iso-copy-cut-list'),
                                            onPressed: () async {
                                              await Clipboard.setData(
                                                  ClipboardData(
                                                      text: summaryText));
                                              if (!summaryContext.mounted) {
                                                return;
                                              }
                                              ScaffoldMessenger.of(
                                                  summaryContext)
                                                ..removeCurrentSnackBar()
                                                ..showSnackBar(SnackBar(
                                                  content: Text(tr(
                                                    'Skopiowano listę cięć CUT',
                                                    'CUT list copied',
                                                  )),
                                                ));
                                            },
                                            icon: const Icon(Icons.copy,
                                                size: 20),
                                            tooltip: tr(
                                              'Kopiuj listę CUT',
                                              'Copy CUT list',
                                            ),
                                          ),
                                          children: [
                                            Align(
                                              alignment: Alignment.centerLeft,
                                              child: SelectableText(
                                                summaryText,
                                                style: theme
                                                    .textTheme.bodySmall
                                                    ?.copyWith(
                                                  fontSize: 13,
                                                  height: 1.4,
                                                ),
                                              ),
                                            ),
                                          ],
                                        ),
                                      );
                                    }),
                                    Text(tr(
                                        'Każdy odcinek jest osobny. Przed cięciem sprawdź wymiary, końce i odjęcia w przeglądzie.',
                                        'Runs are independent. Check dimensions, ends and deductions in review before cutting.')),
                                  ],
                                  ExpansionTile(
                                      tilePadding: EdgeInsets.zero,
                                      maintainState: true,
                                      title: Text(tr(
                                          'Dane rysunku', 'Drawing details')),
                                      children: [
                                        for (final (c, label) in [
                                          (
                                            _drawing,
                                            tr('Numer ISO', 'ISO number')
                                          ),
                                          (_sheet, tr('Arkusz', 'Sheet')),
                                          (_revision, tr('Rewizja', 'Revision'))
                                        ])
                                          Padding(
                                              padding: const EdgeInsets.only(
                                                  bottom: 10),
                                              child: TextField(
                                                  controller: c,
                                                  maxLength: 64,
                                                  onChanged: (_) =>
                                                      setState(() {}),
                                                  decoration: InputDecoration(
                                                      labelText: label,
                                                      counterText: ''))),
                                      ]),
                                ]))))))));
  }
}

Future<bool?> _confirmDiscard(BuildContext context, {required bool run}) {
  FocusScope.of(context).unfocus();
  return showOwnerBoundDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
            title: Text(run
                ? ctx.tr(
                    pl: 'Porzucić zmiany w odcinku?',
                    en: 'Discard changes to this run?')
                : ctx.tr(
                    pl: 'Porzucić niezapisane dane?',
                    en: 'Discard unsaved details?')),
            actions: [
              TextButton(
                  onPressed: () => Navigator.pop(ctx, false),
                  child: Text(ctx.tr(pl: 'Wróć', en: 'Keep editing'))),
              TextButton(
                  onPressed: () => Navigator.pop(ctx, true),
                  child: Text(ctx.tr(pl: 'Porzuć', en: 'Discard'))),
            ],
          ));
}

class _RunDialog extends StatefulWidget {
  const _RunDialog(
      {required this.zoom,
      required this.isPipe,
      required this.atHeader,
      this.lastDn,
      this.initialDn,
      this.suggestion,
      this.review,
      this.reviewPhoto,
      this.source,
      required this.inspectOffset,
      required this.locations,
      this.run,
      this.mm,
      this.pin,
      this.direction,
      this.mode = LocalIsoDimensionMode.axis,
      required this.hasOtherRuns,
      required this.gapMm,
      this.stepIndex,
      this.stepCount,
      this.canPrev = false,
      this.canNext = false,
      this.allowDelete = false});
  final int? lastDn;
  final int? initialDn;
  final IsoTracedSegment? suggestion;
  final OfflineIsoPrint? review;
  final IsoReferencePhoto? reviewPhoto;
  final LocalIsoWitness? source;
  final Future<LocalIsoWitness?> Function(LocalIsoWitness) inspectOffset;
  final int? Function(double?) locations;
  final Future<Rect?> Function(double?, Rect?) zoom;
  final bool Function(Rect) isPipe, atHeader;
  final Rect? pin;
  final LocalIsoRun? run;
  final double? mm;
  final String? direction;
  final LocalIsoDimensionMode mode;
  final bool hasOtherRuns;
  final double gapMm;
  final int? stepIndex;
  final int? stepCount;
  final bool canPrev;
  final bool canNext;
  final bool allowDelete;
  @override
  State<_RunDialog> createState() => _RunDialogState();
}

class _RunDialogState extends State<_RunDialog> {
  final _form = GlobalKey<FormState>();
  late final _initialMm = widget.run == null && widget.mm == null
      ? ''
      : localIsoNumber(widget.run?.mm ?? widget.mm!);
  late final _initialDn =
      widget.run?.dn.toString() ?? widget.initialDn?.toString() ?? '';
  late final LocalIsoEnd? _initialStart = widget.run?.start;
  late final LocalIsoEnd? _initialEnd = widget.run?.end;
  late final _mm = TextEditingController(text: _initialMm);
  late final _dn = TextEditingController(text: _initialDn);
  late LocalIsoEnd? _start = _initialStart, _end = _initialEnd;
  late String? _direction = widget.direction;
  late LocalIsoDimensionMode _mode = widget.mode;
  late double _gapMm = widget.gapMm;
  String tr(String pl, String en) => context.tr(pl: pl, en: en);
  @override
  void dispose() {
    _mm.dispose();
    _dn.dispose();
    super.dispose();
  }

  late LocalIsoWitness? _offset = widget.source;
  late Rect? _pin = widget.pin;
  late double? _pinMm = widget.run?.mm ?? widget.mm;

  Widget _reviewCrop(OfflineIsoPrint print, IsoReferencePhoto photo) {
    final size = photo.size;
    Offset pixel(Offset p) => Offset(p.dx * size.width, p.dy * size.height);
    final box = Rect.fromPoints(pixel(print.box.topLeft), pixel(print.box.bottomRight));
    final span = print.witness.span;
    final d = pixel(span.b) - pixel(span.a);
    final along = d.dy.abs() > d.dx.abs() ? (d.dy < 0 ? d : -d) : (d.dx > 0 ? d : -d);
    final width = box.size.longestSide * 1.5;
    return SizedBox(
      key: const Key('iso-run-digit-crop'),
      width: 68,
      height: 34,
      child: isoPrintDetail(
        source: photo.preview,
        original: size,
        crop: box,
        size: Size(width, width * .6),
        angle: -along.direction,
        rotation: 0,
      ),
    );
  }

  Future<void> _chooseGap(double gap) async {
    if (gap == _gapMm) return;
    if (widget.hasOtherRuns && gap != widget.gapMm) {
      final mm = localIsoNumber(gap);
      final agreed = await showOwnerBoundDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(tr('Zmienić szczelinę na całej liście?',
              'Change the gap for the entire list?')),
          content: Text(tr(
              'Po zapisaniu odcinka przeliczymy wszystkie cięcia ze szczeliną $mm mm na spoinę.',
              'Saving this pipe will recalculate all cuts with a $mm mm gap per weld.')),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(tr('Anuluj', 'Cancel')),
            ),
            FilledButton(
              key: const Key('local-confirm-gap'),
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(tr('Zmień', 'Change')),
            ),
          ],
        ),
      );
      if (!mounted || agreed != true) return;
    }
    setState(() => _gapMm = gap);
    _revealCut();
  }

  Future<void> _pick() async {
    final mm = localIsoMm(_mm.text);
    if (_pin != null && _offset != null) {
      final corrected = await widget.inspectOffset(_offset!);
      if (mounted &&
          corrected != null &&
          corrected.total != null &&
          corrected.bounds == _pin &&
          mm == localIsoMm(_mm.text)) {
        setState(() {
          _offset = corrected;
          _pinMm = corrected.total;
          _mm.text = localIsoNumber(corrected.total!);
        });
      }
      return;
    }
    final selected = await widget.zoom(mm, _pin);
    if (mounted && selected != null && localIsoMm(_mm.text) == mm) {
      setState(() {
        _offset = null;
        _pin = selected;
        _pinMm = mm;
      });
    }
  }

  bool _confirming = false;
  Future<void> _cancel({_RunDialogAction? move}) async {
    if (_confirming) return;
    final dirty = _pin != widget.pin ||
        _offset != widget.source ||
        _mm.text != _initialMm ||
        _dn.text != _initialDn ||
        _start != _initialStart ||
        _end != _initialEnd ||
        _direction != widget.direction ||
        _mode != widget.mode ||
        _gapMm != widget.gapMm;
    if (dirty) {
      _confirming = true;
      final leave = await _confirmDiscard(context, run: true);
      _confirming = false;
      if (!mounted ||
          leave != true ||
          ModalRoute.of(context)?.isCurrent != true) {
        return;
      }
    }
    if (move != null) {
      Navigator.pop<_RunDialogResult>(
          context, (action: move, placed: null, gapMm: widget.gapMm));
    } else {
      Navigator.pop(context);
    }
  }

  final _preview = GlobalKey();

  void _revealCut() {
    if (_start == null || _end == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
      final preview = _preview.currentContext;
      if (preview == null || preview.size?.isEmpty != false) return;
      Scrollable.ensureVisible(preview,
          alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
          duration: MediaQuery.disableAnimationsOf(context)
              ? Duration.zero
              : const Duration(milliseconds: 180),
          curve: Curves.easeOut);
    });
  }

  Widget _suggestEnds() {
    final segment = widget.suggestion;
    if (segment == null || _pin != segment.print.box ||
        _mode != LocalIsoDimensionMode.axis) {
      return const SizedBox.shrink();
    }
    // A disconnected end is not evidence of an open pipe. Let the
    // fitter confirm the angle and fitting family before any deduction.
    LocalIsoEnd? proposed(IsoRouteComponentKind kind) => switch (kind) {
          IsoRouteComponentKind.elbow90 ||
          IsoRouteComponentKind.elbow45 ||
          IsoRouteComponentKind.tee => _endFromComponent(kind),
          _ => null,
        };
    final a = _start == null ? proposed(segment.startComponent) : null;
    final b = _end == null ? proposed(segment.endComponent) : null;
    if (a == null && b == null) return const SizedBox.shrink();
    final names = [
      if (a != null) '${tr("Początek", "Start")} · ${_endName(context, a)}',
      if (b != null) '${tr("Koniec", "End")} · ${_endName(context, b)}',
    ];
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(tr('Sprawdź propozycję z przebiegu rury',
            'Check the fittings suggested by the route')),
        const SizedBox(height: 6),
        OutlinedButton.icon(
          key: const Key('local-suggest-ends'),
          icon: const Icon(Icons.check, size: 18),
          label: Text(names.join('\n')),
          style: OutlinedButton.styleFrom(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          ),
          onPressed: () {
            setState(() {
              _start ??= a;
              _end ??= b;
            });
            _revealCut();
          },
        ),
      ]),
    );
  }

  Widget _cutPreview() {
    final dn = int.tryParse(_dn.text.trim());
    final iso = localIsoMm(_mm.text);
    if (dn == null || iso == null || _start == null || _end == null) {
      return const SizedBox.shrink();
    }
    final isPl = tr('pl', 'en') == 'pl';
    final breakdown = calculateLocalIsoCut(
      isoMm: iso,
      dn: dn,
      start: _start!,
      end: _end!,
      mode: _mode,
      gapMm: _gapMm,
    );
    final cut = breakdown.cutMm;
    final ok = breakdown.isValid;
    final colors = Theme.of(context).colorScheme;
    return Container(
      key: const Key('local-cut-preview'),
      width: double.infinity,
      margin: const EdgeInsets.only(top: 12),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(12),
        color: ok ? colors.primaryContainer : colors.errorContainer,
      ),
      child: DefaultTextStyle.merge(
        style: TextStyle(
            color: ok ? colors.onPrimaryContainer : colors.onErrorContainer),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          if (cut == null)
            Text(tr('Sprawdź odjęcia kształtek przed cięciem.',
                'Verify fitting takeouts before cutting.'))
          else if (cut <= 0)
            Text(tr('Odjęcia są za duże. Sprawdź DN i wymiar ISO.',
                'Takeouts are too large. Check DN and ISO length.'))
          else ...[
            Text(
              'CUT ${localIsoNumber(cut)} mm',
              style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16),
            ),
            const SizedBox(height: 3),
            Text(
              formatLocalIsoCutBreakdown(breakdown, polish: isPl),
              style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
            ),
            Text(
              _mode == LocalIsoDimensionMode.axis
                  ? tr('ASME B16.9 · DN$dn · wymiar do osi',
                      'ASME B16.9 · DN$dn · to centreline')
                  : tr('Wymiar do lica / korpus · DN$dn (bez odjęć kształtek)',
                      'Face-to-face / body · DN$dn (no fitting takeouts)'),
              style: const TextStyle(fontSize: 11.5),
            ),
          ]
        ]),
      ),
    );
  }

  _PlacedRun _buildPlacedRun() => (
        pin: _pin,
        offset: _pin != null ? _offset : null,
        direction: _direction,
        mode: _mode,
        run: (
          mm: localIsoMm(_mm.text)!,
          dn: int.parse(_dn.text.trim()),
          start: _start!,
          end: _end!
        )
      );

  bool _submitted = false;
  void _submit({_RunDialogAction action = _RunDialogAction.save}) {
    if (!_submitted) setState(() => _submitted = true);
    final invalid = _form.currentState!.validateGranularly();
    if (invalid.isNotEmpty) {
      final first = invalid.first;
      FocusScope.of(context).unfocus();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (first.mounted) {
          Scrollable.ensureVisible(first.context, alignment: .6);
        }
      });
      return;
    }
    Navigator.pop<_RunDialogResult>(
      context,
      (action: action, placed: _buildPlacedRun(), gapMm: _gapMm),
    );
  }

  void _goPrev() {
    // Navigation alone must never validate an unseen length or fitting.
    if (widget.review != null) {
      _cancel(move: _RunDialogAction.prev);
      return;
    }
    final valid = _form.currentState?.validate() == true;
    Navigator.pop<_RunDialogResult>(
      context,
      (action: _RunDialogAction.prev,
       placed: valid ? _buildPlacedRun() : null,
       gapMm: _gapMm),
    );
  }

  @override
  Widget build(BuildContext context) {
    final fixedPipe = _pin != null && widget.isPipe(_pin!) && _offset == null;
    final review = widget.review;
    final stepTitle = widget.stepIndex != null && widget.stepCount != null
        ? tr('Odcinek ${widget.stepIndex! + 1} / ${widget.stepCount}',
            'Pipe run ${widget.stepIndex! + 1} / ${widget.stepCount}')
        : tr('Odcinek', 'Pipe run');
    return AlertDialog(
        insetPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        titlePadding: review == null ? null : const EdgeInsets.fromLTRB(16, 8, 8, 0),
        contentPadding: review == null ? null : const EdgeInsets.fromLTRB(16, 8, 16, 8),
        actionsPadding: review == null ? null : const EdgeInsets.fromLTRB(8, 0, 8, 8),
        actionsAlignment: review == null ? null : MainAxisAlignment.spaceEvenly,
        title: Row(children: [
          if (review != null && widget.canPrev)
            IconButton(
              key: const Key('local-iso-prev-run'),
              onPressed: _goPrev,
              tooltip: tr('Poprzedni', 'Previous'),
              icon: const Icon(Icons.arrow_back),
            ),
          Expanded(child: Text(stepTitle,
              style: review == null ? null : Theme.of(context).textTheme.titleMedium)),
          if (review != null)
            IconButton(
              tooltip: tr('Anuluj', 'Cancel'),
              onPressed: _cancel,
              icon: const Icon(Icons.close),
            ),
          if (fixedPipe && review == null)
            IconButton(
                key: const Key('iso-unpin-place'),
                tooltip: tr('Odepnij miejsce', 'Unpin location'),
                onPressed: () => setState(() => _pin = null),
                icon: const Icon(Icons.link_off)),
          if (review == null)
            IconButton(
              key: fixedPipe ? const Key('iso-compare-places') : null,
              onPressed: _pick,
              tooltip: tr('Podgląd ISO', 'ISO preview'),
              icon: const Icon(Icons.zoom_in)),
        ]),
        content: SizedBox(
            width: 390,
            child: SingleChildScrollView(
                child: Form(
                    key: _form,
                    canPop: false,
                    onPopInvokedWithResult: (didPop, _) {
                      if (!didPop) _cancel();
                    },
                    autovalidateMode: _submitted
                        ? AutovalidateMode.onUserInteraction
                        : AutovalidateMode.disabled,
                    child: Column(mainAxisSize: MainAxisSize.min, children: [
                      if (review != null)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 4),
                          child: OutlinedButton(
                            key: const Key('iso-compare-places'),
                            onPressed: _pick,
                            style: OutlinedButton.styleFrom(
                              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                            ),
                            child: Row(children: [
                              const Icon(Icons.zoom_in, size: 20),
                              const SizedBox(width: 8),
                              Expanded(child: Text(tr('Pokaż na rysunku', 'Show on drawing'))),
                              if (review.witness.sourcePrint case final bytes?)
                                Image.memory(bytes,
                                    key: const Key('iso-run-source'),
                                    width: 68, height: 34, fit: BoxFit.contain,
                                    semanticLabel: tr('Cyfry z oryginału', 'Printed digits'))
                              else if (review.readings.length > 1 && widget.reviewPhoto != null)
                                _reviewCrop(review, widget.reviewPhoto!),
                            ]),
                          ),
                        ),
                      if (review != null && review.readings.length > 1) ...[
                        Text(tr('Którą liczbę widzisz?', 'Which number do you see?')),
                        ValueListenableBuilder<TextEditingValue>(
                          valueListenable: _mm,
                          builder: (context, value, _) => Wrap(
                            alignment: WrapAlignment.center,
                            spacing: 8,
                            children: [
                              for (final mm in review.readings)
                                ChoiceChip(
                                  key: ValueKey('iso-run-use-${localIsoNumber(mm)}'),
                                  label: Text('${localIsoNumber(mm)} mm'),
                                  showCheckmark: false,
                                  selected: localIsoMm(value.text) == mm,
                                  onSelected: (_) {
                                    final digits = localIsoNumber(mm);
                                    _mm.value = TextEditingValue(
                                      text: digits,
                                      selection: TextSelection.collapsed(offset: digits.length),
                                    );
                                  },
                                ),
                            ],
                          ),
                        ),
                      ],
                      if (_pin != null && _offset != null)
                        Text(_offset!.formula)
                      else if (!fixedPipe)
                        Text(tr('Podaj wymiar z rysunku przed odjęciami.',
                            'Enter the drawing dimension before deductions.')),
                      const SizedBox(height: 16),
                      TextFormField(
                          key: const Key('local-mm'),
                          controller: _mm,
                          onFieldSubmitted: (_) => _revealCut(),
                          onChanged: (value) {
                            // A verified pipe is anchored by both tips, even when
                            // the fitter corrects OCR. A loose number is not.
                            if (_pin != null && !widget.isPipe(_pin!) &&
                                localIsoMm(value) != _pinMm) {
                              setState(() => _pin = null);
                            }
                          },
                          keyboardType: numberKeyboard(),
                          inputFormatters: numberInputFormatters(),
                          decoration: InputDecoration(
                              labelText:
                                  tr('Wymiar ISO (mm)', 'ISO dimension (mm)'),
                              errorMaxLines: 3),
                          validator: (s) => localIsoMm(s ?? '') == null
                              ? tr('Wpisz mm, np. 1500,5',
                                  'Enter mm, e.g. 1500.5')
                              : null),
                      ValueListenableBuilder<TextEditingValue>(
                        valueListenable: _mm,
                        builder: (context, value, _) {
                          final mm = localIsoMm(value.text);
                          if (fixedPipe) return const SizedBox.shrink();
                          if (_pin != null) {
                            return Padding(
                                padding: const EdgeInsets.only(top: 12),
                                child: Row(children: [
                                  Expanded(
                                      child: TextButton.icon(
                                          key: const Key('iso-compare-places'),
                                          onPressed: _pick,
                                          icon: const Icon(
                                              Icons.push_pin_outlined),
                                          label: Text(_offset != null
                                              ? tr('Sprawdź rzuty',
                                                  'Check projections')
                                              : tr('Pokaż miejsce',
                                                  'Show pin')))),
                                  IconButton(
                                      key: const Key('iso-unpin-place'),
                                      tooltip: tr(
                                          'Odepnij miejsce', 'Unpin location'),
                                      onPressed: () =>
                                          setState(() => _pin = null),
                                      icon: const Icon(Icons.link_off))
                                ]));
                          }
                          final count = widget.locations(mm);
                          if (count == null || count == 1) {
                            return const SizedBox.shrink();
                          }
                          return Padding(
                            padding: const EdgeInsets.only(top: 12),
                            child: TextButton.icon(
                              key: const Key('iso-compare-places'),
                              icon: const Icon(Icons.image_search_outlined),
                              onPressed: _pick,
                              label: Text(count == 0
                                  ? tr('Sprawdź na całym zdjęciu',
                                      'Location unknown. Check photo')
                                  : tr('Pokaż miejsca ($count)',
                                      'Compare on photo ($count)')),
                            ),
                          );
                        },
                      ),
                      const SizedBox(height: 12),
                      TextFormField(
                          key: const Key('local-dn'),
                          controller: _dn,
                          onFieldSubmitted: (_) => _revealCut(),
                          keyboardType: numberKeyboard(decimal: false),
                          inputFormatters:
                              numberInputFormatters(decimal: false),
                          decoration: InputDecoration(
                              labelText: 'DN',
                              errorMaxLines: 3,
                              suffixIcon: widget.lastDn == null
                                  ? null
                                  : TextButton(
                                      key: const Key('local-repeat-dn'),
                                      onPressed: () {
                                        _dn.text = widget.lastDn.toString();
                                        _dn.selection = TextSelection.collapsed(
                                            offset: _dn.text.length);
                                      },
                                      child: Text(tr('Użyj DN ${widget.lastDn}',
                                          'Use DN ${widget.lastDn}')),
                                    )),
                          validator: (s) => RegExp(r'^[1-9][0-9]{0,3}$')
                                  .hasMatch(s?.trim() ?? '')
                              ? null
                              : tr('Wpisz DN z rysunku',
                                  'Enter the drawing DN')),
                      if (_pin != null && widget.atHeader(_pin!))
                        Padding(
                          padding: const EdgeInsets.only(top: 12),
                          child: Text(tr(
                              'Rura dochodzi do przewodu poprzecznego. Sprawdź na rysunku, czy na końcu jest trójnik.',
                              'The pipe meets a header. Check the drawing for a tee at the end.'),
                              key: const Key('iso-header-end')),
                        ),
                      _suggestEnds(),
                      for (final first in [true, false])
                        Padding(
                            padding: const EdgeInsets.only(top: 12),
                            child: DropdownButtonFormField<LocalIsoEnd>(
                                key: Key(first ? 'local-start' : 'local-end'),
                                isExpanded: true,
                                initialValue: first ? _start : _end,
                                decoration: InputDecoration(
                                    labelText: first
                                        ? tr('Początek', 'Start')
                                        : tr('Koniec', 'End'),
                                    errorMaxLines: 3),
                                validator: (v) => v == null
                                    ? tr('Wskaż zakończenie', 'Choose an end')
                                    : null,
                                items: [
                                  for (final v in LocalIsoEnd.values)
                                    DropdownMenuItem(
                                        value: v,
                                        child: Text(_endName(context, v)))
                                ],
                                onChanged: (v) {
                                  setState(() {
                                    if (first) {
                                      _start = v;
                                    } else {
                                      _end = v;
                                    }
                                  });
                                  _revealCut();
                                })),
                      Padding(
                        padding: const EdgeInsets.only(top: 12),
                        child: DropdownButtonFormField<String?>(
                          key: const Key('local-direction'),
                          isExpanded: true,
                          initialValue: _direction,
                          decoration: InputDecoration(
                            labelText: tr('Kierunek (opcjonalnie)', 'Direction (optional)'),
                          ),
                          items: [
                            DropdownMenuItem<String?>(
                              value: null,
                              child: Text(_directionName(context, null)),
                            ),
                            for (final d in _isoDirections)
                              DropdownMenuItem<String?>(
                                value: d,
                                child: Text(_directionName(context, d)),
                              ),
                          ],
                          onChanged: (v) => setState(() => _direction = v),
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.only(top: 12),
                        child: SegmentedButton<LocalIsoDimensionMode>(
                          key: const Key('local-dim-mode'),
                          showSelectedIcon: false,
                          expandedInsets: EdgeInsets.zero,
                          style: SegmentedButton.styleFrom(
                            padding: const EdgeInsets.symmetric(horizontal: 6),
                            textStyle: Theme.of(context).textTheme.labelLarge?.copyWith(
                              fontSize: 13, height: 1.15, fontWeight: FontWeight.w600,
                            ),
                          ),
                          segments: [
                            ButtonSegment(
                              value: LocalIsoDimensionMode.axis,
                              label: Text(tr('Do osi', 'To axis')),
                            ),
                            ButtonSegment(
                              value: LocalIsoDimensionMode.face,
                              label: Text(tr('Do lica / korpus', 'Face / body'),
                                  textAlign: TextAlign.center, maxLines: 2),
                            ),
                          ],
                          selected: {_mode},
                          onSelectionChanged: (next) {
                            setState(() => _mode = next.first);
                            _revealCut();
                          },
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.only(top: 8),
                        child: Text(tr('Szczelina na spoinę', 'Gap per weld'),
                            style: Theme.of(context).textTheme.labelMedium),
                      ),
                      Wrap(
                        key: const Key('local-gap-selector'),
                        alignment: WrapAlignment.center,
                        spacing: 6,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          for (final g in const [0.0, 2.0, 3.0])
                            ChoiceChip(
                              key: ValueKey('local-gap-${g.toInt()}'),
                              visualDensity: VisualDensity.compact,
                              label: Text('${g.toInt()} mm',
                                  style: const TextStyle(fontSize: 12)),
                              selected: _gapMm == g,
                              onSelected: (_) => _chooseGap(g),
                            ),
                        ],
                      ),
                      ListenableBuilder(
                        key: _preview,
                        listenable: Listenable.merge([_mm, _dn]),
                        builder: (_, __) => _cutPreview(),
                      ),
                    ])))),
        actions: [
          if (widget.allowDelete)
            TextButton(
              key: const Key('local-delete'),
              onPressed: () => Navigator.pop<_RunDialogResult>(
                context,
                (action: _RunDialogAction.delete, placed: null, gapMm: widget.gapMm),
              ),
              child: Text(tr('Usuń', 'Delete')),
            ),
          if (widget.canPrev && review == null)
            OutlinedButton.icon(
              key: const Key('local-iso-prev-run'),
              onPressed: _goPrev,
              icon: const Icon(Icons.arrow_back, size: 16),
              label: Text(tr('Poprzedni', 'Prev')),
            ),
          if (review == null)
            TextButton(onPressed: _cancel, child: Text(tr('Anuluj', 'Cancel'))),
          if (review != null && widget.canNext && widget.run == null)
            TextButton(
              key: const Key('local-iso-skip-run'),
              onPressed: () => _cancel(move: _RunDialogAction.skip),
              child: Text(tr('Pomiń', 'Skip')),
            ),
          if (review != null && widget.canNext)
            TextButton(
              key: const Key('local-add'),
              onPressed: () => _submit(),
              child: Text(tr('Zapisz', 'Save')),
            ),
          if (widget.canNext)
            FilledButton.icon(
              key: const Key('local-iso-next-run'),
              onPressed: () => _submit(action: _RunDialogAction.saveAndNext),
              icon: const Icon(Icons.arrow_forward, size: 16),
              style: review == null ? null : FilledButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 12)),
              label: Text(review != null
                  ? tr('Dalej', 'Next')
                  : tr('Zapisz i następny', 'Save & next')),
            ),
          if (review == null || !widget.canNext)
            FilledButton(
              key: const Key('local-add'),
              onPressed: () => _submit(),
              child: Text(widget.run != null
                  ? tr('Zapisz', 'Save')
                  : tr('Dodaj', 'Add')))
        ]);
  }
}

