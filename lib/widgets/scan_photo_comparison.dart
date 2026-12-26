import 'dart:io';
import 'dart:math' as math;
import 'iso_print_detail.dart';
import 'dart:ui' show ClipOp;
import 'package:flutter/material.dart';
import '../i18n/app_language.dart';
import '../services/iso_dimension_locations.dart';
import '../services/iso_dimension_dots.dart';
import '../services/local_iso_dimensions.dart';
import 'account_session_popup.dart';
import 'number_field.dart' show numberInputFormatters, numberKeyboard;
import 'workshop_app_bar.dart';

/// Use one bounded decode for the scanner, cut review and measurement view.
/// A width-only target can otherwise expand a narrow strip to many megapixels.
ResizeImage scanDrawingImage(File file) => ResizeImage(FileImage(file),
    width: 2048, height: 2048, policy: ResizeImagePolicy.fit);

enum IsoPrintCheck {
  none, disputed, confirmed, unlocated, shared, entered;

  bool get needsManualLocation => this == unlocated || this == shared || this == entered;
}

/// Compare with the original local sheet. Step between distinct printed
/// locations without assigning any of them to the cut list.
class ScanPhotoComparison extends StatefulWidget {
  const ScanPhotoComparison(
      {super.key,
      this.path,
      this.dimensionEditor = false,
      this.comparingInk = false,
      this.anchoredOnly = false,
      this.projection,
      this.routeEnds,
      this.onPreviewTurn,
      this.initialTurns = 0,
      this.printCheck = IsoPrintCheck.none,
      this.search,
      this.fieldMeasurement,
      this.sourceChanged = false,
      this.lookup,
      this.trace,
      this.targetMm,
      this.allowPlain = false,
      this.onCandidate,
      this.lines,
      this.verified,
      this.onLine,
      this.savedManual,
      this.onManual,
      this.pending,
      this.compareFirst,
      this.dimensions = const [],
      this.offlineWitnesses = const {},
      this.preview,
      required this.title,
      required this.fields,
      required this.actions})
      : photoOnly = false,
        comparePlaces = false,
        allowPin = false,
        offlineReadings = const [],
        editOfflineOffset=false,
        enterOfflineLength=false,
        editLine = null,
        bookmark = null,
        initialPlace = 0,
        dimensionLabel = '',
        assert((path == null) != (preview == null));

  /// Scanner preview before any request, without a path or editing actions.
  const ScanPhotoComparison.photo(
      {super.key,
      required ImageProvider image,
      this.allowPin = false,
      this.offlineReadings = const [],
      this.editOfflineOffset=false,
      this.enterOfflineLength=false,
      this.offlineWitnesses = const {},
      this.comparePlaces = false,
      this.editLine,
      this.savedManual,
      this.bookmark,
      this.verified,
      this.anchoredOnly = false,
      this.printCheck = IsoPrintCheck.none,
      this.sourceChanged = false,
      this.lookup,
      this.trace,
      this.targetMm,
      this.allowPlain = false,
      this.initialPlace = 0,
      this.onPreviewTurn,
      this.initialTurns = 0,
      required this.title,
      this.dimensions = const [],
      this.dimensionLabel = ''})
      : preview = image,
        photoOnly = true,
        projection = null,
        onCandidate = null,
        lines = null,
        onLine = null,
        onManual = null,
        pending = null,
        compareFirst = null,
        dimensionEditor = false,
        comparingInk = false,
        routeEnds = null,
        search = null,
        fieldMeasurement = null,
        path = null,
        fields = const SizedBox.shrink(),
        actions = const [];

  final IsoLocationCache? lookup;
  final IsoOffsetHint? projection;
  final IsoDimensionTrace? trace;
  final IsoFieldMeasurement? fieldMeasurement;
  final double? targetMm;
  final bool allowPlain;
  final ValueChanged<double>? onCandidate;
  final IsoLineRequest? lines;
  final IsoPhotoIndex? verified;
  final ValueChanged<IsoDimensionTrace?>? onLine;
  final IsoUnreadLine? savedManual;
  final IsoPendingPrint? pending;
  final ({int number, VoidCallback open})? compareFirst;
  final ValueChanged<IsoUnreadLine?>? onManual;
  final bool photoOnly, allowPin, dimensionEditor, comparingInk;
  final bool comparePlaces;
  final VoidCallback? editLine;
  final ({(String, String) route, bool pinned, List<IsoDimensionTrace> options,
      ValueChanged<IsoDimensionTrace?> select})? bookmark;
  final IsoPrintCheck printCheck;
  final IsoPrintSearch? search;

  /// A specific run must never jump to another occurrence of its length.
  final bool anchoredOnly;

  /// A different reference sheet may be viewed, but cannot inherit markers.
  final bool sourceChanged;
  final int initialPlace, initialTurns;
  final ValueChanged<int>? onPreviewTurn;
  final List<Rect> dimensions;
  final Map<Rect,LocalIsoWitness> offlineWitnesses;
  final List<double> offlineReadings;
  final bool editOfflineOffset, enterOfflineLength;
  final String dimensionLabel;
  final String? path;
  final ImageProvider? preview;
  final String title;
  final (String, String)? routeEnds;
  final Widget fields;
  final List<Widget> actions;
  @override
  State<ScanPhotoComparison> createState() => _ScanPhotoComparisonState();
}

class _ScanPhotoComparisonState extends State<ScanPhotoComparison> {
  final transform = TransformationController();
  final scroll = ScrollController();
  bool full = false;
  bool _contrast = false;
  late int turns = widget.initialTurns % 4;
  Offset? detail;
  Size? viewport;
  Size? raster;
  late final ImageProvider source =
      widget.preview ?? scanDrawingImage(File(widget.path!));
  late final ImageStream stream = source.resolve(ImageConfiguration.empty);
  late final ImageStreamListener measure = ImageStreamListener((info, _) {
    raster = Size(info.image.width.toDouble(), info.image.height.toDouble());
    final cache = widget.lookup;
    // The preflight already flagged a possible degree symbol. A second
    // OCR pass here could only point at a different occurrence of the number.
    if (!widget.sourceChanged && widget.savedManual == null && cache != null &&
        widget.search?.possibleAngle != true) {
      _locate(cache.locate(info.image, allowPlain: widget.allowPlain, verified: widget.verified));
    }
    info.dispose();
    if (mounted && _hasFocus) setState(() {});
  }, onError: (Object error, StackTrace? trace) {
    if (widget.lookup != null) _locate(Future.value(null));
  });

  IsoLocations? _index;
  bool _finished = false;
  Rect? _possible;
  bool _showPossible = false;
  // Corrections change the cut input, never the number printed on paper.
  // Use only the original, hash-verified label and its witness line.
  IsoDimensionTrace? get _trace => widget.trace;
  bool get _editingOriginal => _trace != null && widget.targetMm != _trace!.mm;
  double? get _printedMm => _trace?.mm ?? widget.targetMm;
  Rect? get _repeat {
    final trace = _trace;
    if (trace == null || widget.sourceChanged || widget.lookup == null) return null;
    return widget.verified?.checkedRepeat(_index, trace);
  }

  List<Rect> get _printed {
    if (widget.lookup == null) return widget.dimensions;
    if (_repeat case final box?) return [box];
    return _index?[_printedMm] ?? const [];
  }
  IsoDotLine? _span(Offset label) =>
      isoPrintedSpan(widget.lookup?.lines ?? const [], label);
  Rect? get _estimate {
    final trace = _trace;
    if (!_finished || trace == null || trace.match(_printed) != null) {
      return null;
    }
    final span = _span(trace.label);
    if (span == null || _printed.any((box) => _span(box.center) == span)) {
      return null;
    }
    final vertical =
        (span.a.dy - span.b.dy).abs() > (span.a.dx - span.b.dx).abs() * 2;
    return Rect.fromCenter(
            center: trace.label,
            width: vertical ? .044 : .084,
            height: vertical ? .116 : .086)
        .intersect(const Rect.fromLTWH(0, 0, 1, 1));
  }

  Rect? get _pendingBox {
    final pending = widget.pending;
    if (pending == null || widget.sourceChanged || !widget.dimensionEditor ||
        _trace != null || widget.lines != null) {
      return null;
    }
    return widget.verified?.pendingBox(_index, pending);
  }

  List<Rect> get _locations {
    // Typing the same length as a different pipe must not move this view.
    if (widget.sourceChanged || _manual != null) return const [];
    // A typed number must never move the marker to the other occurrence.
    if (widget.pending != null) {
      final box = _pendingBox;
      return box == null ? const [] : [box];
    }
    if (widget.printCheck.needsManualLocation) {
      return _showPossible && _possible != null ? [_possible!] : const [];
    }
    if (widget.fieldMeasurement case final field?) {
      final box = field.locate(widget.lookup?.lines ?? const [], _index);
      return box == null ? const [] : [box];
    }
    final bookmark = widget.bookmark;
    if (bookmark != null && !bookmark.pinned) {
      return _printed.where((box) => _choice(box) != null).toList();
    }
    final candidates = [..._printed, if (_estimate case final box?) box];
    final trace = _trace;
    if (trace == null) return widget.anchoredOnly ? const [] : candidates;
    final original =
        trace.match(candidates, lines: widget.lookup?.lines ?? const []);
    // Never auto-focus another pipe just because the numbers are equal.
    if (original == null) return const [];
    return widget.anchoredOnly || widget.lines != null || _editingOriginal ? [original] : candidates;
  }

  // Keep the caution frame separate from all selectable dimensions.
  // Never synthesize a witness line from an angle or a cached number.
  Rect? get _angleBox {
    final image = raster;
    if (image == null || widget.sourceChanged || !widget.dimensionEditor ||
        widget.printCheck != IsoPrintCheck.unlocated) {
      return null;
    }
    final label = widget.search?.angleLabel;
    if (label == null) return null;
    final side = image.shortestSide * .10;
    return Rect.fromCenter(center: label,
        width: side / image.width, height: side / image.height)
        .intersect(const Rect.fromLTWH(0, 0, 1, 1));
  }

  IsoDotLine? get _outlet {
    final request = widget.lines;
    if (request == null || widget.sourceChanged || _trace != null ||
        !widget.dimensionEditor || widget.printCheck != IsoPrintCheck.none) {
      return null;
    }
    return widget.verified?.outletFor(request);
  }

  bool get _hasFocus => _manual != null || _outlet != null || _angleBox != null || _locations.isNotEmpty;

  Rect? get _matched =>
      _trace?.match(_locations, lines: widget.lookup?.lines ?? const []);
  LocalIsoWitness? get _offline =>
      widget.lookup != null ||
          widget.sourceChanged ||
          widget.offlineWitnesses.isEmpty ||
          _locations.isEmpty
      ? null
      : _corrected ?? widget.offlineWitnesses[_locations[_place]];
  LocalIsoWitness? _corrected;

  int _leg = 0;
  final _seenLegs = <int>{0};
  LocalIsoLeg? get _offlineLeg {
    final legs = _offline?.legs;
    return legs == null || legs.isEmpty
        ? null
        : legs.elementAtOrNull(_leg) ?? legs.first;
  }

  void _focusLeg(int next) {
    if (next < 0 || next >= (_offline?.legs.length ?? 0)) return;
    transform.value = Matrix4.identity();
    setState(() {
      _leg = next;
      _seenLegs.add(next);
      _framed = false;
    });
  }

  Future<void> _correctLeg(LocalIsoWitness source) async {
    final n = _leg;
    final mm = await _askLength(source, projection: n);
    if (!mounted || mm == null || _offline != source || n != _leg) return;
    setState(() => _corrected = source.withLength(n, mm));
  }

  Future<void> _enterLength() async {
    final source = _offline;
    if (source == null || !widget.enterOfflineLength || source.isOffset) return;
    final result = await _askLength(source);
    if (mounted && result != null && _offline == source &&
        ModalRoute.of(context)?.isCurrent == true) {
      Navigator.pop(context, result);
    }
  }

  Future<double?> _askLength(LocalIsoWitness source, {int? projection}) {
    final leg = projection == null ? null : source.legs[projection];
    final form = GlobalKey<FormState>();
    final initial = leg?.mm == null ? '' : localIsoNumber(leg!.mm!);
    var value = initial;
    return showOwnerBoundDialog<double>(
      context: context,
      builder: (ctx) {
        void submit() {
          if (form.currentState!.validate()) {
            Navigator.pop(ctx, localIsoMm(value)!);
          }
        }

        final tight =
            MediaQuery.sizeOf(ctx).height -
                MediaQuery.viewInsetsOf(ctx).bottom <
            360;
        return AlertDialog(
          scrollable: true,
          insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
          titlePadding: EdgeInsets.fromLTRB(20, tight ? 8 : 18, 16, 0),
          contentPadding: EdgeInsets.fromLTRB(
            20,
            tight ? 4 : 12,
            20,
            tight ? 0 : 12,
          ),
          title: Text(projection == null
              ? tr('Wymiar z rysunku', 'Drawing dimension')
              : tr(
                  'Rzut ${projection + 1} z ${source.legs.length}',
                  'Leg ${projection + 1} of ${source.legs.length}',
                )),
          content: Form(
            key: form,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (raster != null) ...[
                  if (leg?.box == Rect.zero)
                    _inkCrop(raster!, Rect.zero, contextLine: leg!.span)
                  else
                    _turnableInk(leg?.box ?? _locations[_place],
                        contextLine: source.unread ? source.span : null),
                  SizedBox(height: tight ? 8 : 14),
                ],
                TextFormField(
                  key: Key(leg == null ? 'iso-line-value' : 'iso-leg-value'),
                  initialValue: initial,
                  autofocus: true,
                  decoration: InputDecoration(
                    helperText: source.partial
                        ? tr('Przepisz wszystkie cyfry z oryginału.',
                            'Copy every digit from the original.')
                        : null,
                    helperMaxLines: 2,
                    labelText: leg == null
                        ? tr('Wymiar ISO (mm)', 'ISO dimension (mm)')
                        : tr('Rzut (mm)', 'Projection (mm)'),
                    errorMaxLines: 2,
                  ),
                  keyboardType: numberKeyboard(),
                  inputFormatters: numberInputFormatters(),
                  onChanged: (v) => value = v,
                  onFieldSubmitted: (_) => submit(),
                  validator: (text) {
                    final mm = localIsoMm(text ?? '');
                    return mm == null || (projection != null && source.withLength(projection, mm) == null)
                        ? tr('Sprawdź wymiar w mm', 'Check length in mm')
                        : null;
                  },
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text(tr('Anuluj', 'Cancel')),
            ),
            FilledButton(
              key: Key(leg == null ? 'iso-line-save' : 'iso-leg-save'),
              onPressed: submit,
              child: Text(leg == null
                  ? tr('Użyj wymiaru', 'Use length')
                  : tr('Przelicz', 'Recalculate')),
            ),
          ],
        );
      },
    );
  }

  Widget _offsetPanel(LocalIsoWitness offset, {bool selecting = false}) {
    final missing = List.generate(
      offset.legs.length,
      (i) => i,
    ).where((i) => !_seenLegs.contains(i)).firstOrNull;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          tr('Rzuty skosu · mm', 'Offset projections · mm'),
          style: Theme.of(context).textTheme.labelLarge,
        ),
        Wrap(
          alignment: WrapAlignment.center,
          spacing: 6,
          children: [
            for (final (i, leg) in offset.legs.indexed)
              ChoiceChip(
                key: ValueKey('iso-local-leg-$i'),
                showCheckmark: false,
                selected: i == _leg,
                onSelected: (_) => _focusLeg(i),
                label: Text(leg.mm == null ? '?' : localIsoNumber(leg.mm!)),
              ),
            if (selecting)
              IconButton(
                key: const Key('iso-edit-leg'),
                tooltip: tr('Popraw wybrany rzut', 'Correct selected leg'),
                icon: const Icon(Icons.edit_outlined, size: 19),
                onPressed: () => _correctLeg(offset),
              ),
          ],
        ),
        Text(
          offset.total == null
              ? tr('Brakuje jednego rzutu', 'One projection is missing')
              : offset.formula,
          key: const Key('iso-local-formula'),
          textAlign: TextAlign.center,
          style: Theme.of(context).textTheme.titleSmall,
        ),
        if (selecting) ...[
          const SizedBox(height: 6),
          if (offset.total == null &&
              (_offlineLeg?.mm == null || missing == null))
            FilledButton.icon(
              key: const Key('iso-add-leg'),
              onPressed: () {
                _focusLeg(offset.legs.indexWhere((l) => l.mm == null));
                _correctLeg(offset);
              },
              icon: const Icon(Icons.edit_outlined, size: 18),
              label: Text(tr('Wpisz brakujący rzut', 'Enter missing leg')),
            )
          else
            FilledButton.icon(
              key: Key(missing == null ? 'iso-use-skew' : 'iso-check-leg'),
              onPressed: missing != null
                  ? () => _focusLeg(missing)
                  : () => Navigator.pop(context, offset),
              icon: Icon(
                missing == null ? Icons.check : Icons.arrow_forward,
                size: 18,
              ),
              label: Text(
                missing == null
                    ? tr(
                        'Użyj skosu ${localIsoNumber(offset.total!)} mm',
                        'Use offset ${localIsoNumber(offset.total!)} mm',
                      )
                    : tr(
                        'Sprawdź rzut ${missing + 1} z ${offset.legs.length}',
                        'Check leg ${missing + 1} of ${offset.legs.length}',
                      ),
              ),
            ),
        ],
      ],
    );
  }

  IsoDotLine? get _visibleSpan {
    if (_locations.isEmpty) return null;
    final leg = widget.projection;
    if (leg != null && leg.trace == _trace && _locations.singleOrNull == leg.box) {
      return (a: leg.trace.a, b: leg.trace.b);
    }
    if (widget.lookup == null) return _offlineLeg?.span ?? _offline?.span;
    return _span(_locations[_place].center);
  }

  // A repeated number, estimate or disputed read must never become
  // the source thumbnail while a fitter edits the dimension.
  Rect? get _editorPrint {
    if (!widget.dimensionEditor || !_finished || widget.sourceChanged ||
        _showPossible || _trace == null || !_lineVisible || _approximate ||
        _uncertainPrint || widget.comparingInk || _locations.length != 1) {
      return null;
    }
    final box = _matched;
    return _printed.contains(box) ? box : null;
  }

  bool get _lineVisible => _visibleSpan != null;
  bool get _uncertainPrint =>
      _index?[_printedMm]?.isEmpty == true && _repeat == null;
  // A repeated number can be inspected without changing which segment
  // the editor will confirm. Never submit while showing a different print.
  int? get _returnPlace {
    if (!widget.dimensionEditor || _trace == null) return null;
    final places = _locations;
    if (places.length < 2) return null;
    final original = _matched;
    if (original == null) return null;
    final index = places.indexOf(original);
    return index >= 0 && index != _place ? index : null;
  }

  Color get _annotationColor => _manual != null || widget.pending != null || _showPossible || widget.fieldMeasurement != null ||
          _editingOriginal ||
          _approximate ||
          _returnPlace != null
      ? const Color(0xff9a4806)
      : const Color(0xff06685e);
  bool get _approximate =>
      _estimate != null &&
      (_editingOriginal ||
          (widget.anchoredOnly
              ? _matched == _estimate
              : _place == _printed.length));
  Future<void> _locate(Future<IsoLocations?> pending) async {
    final request = widget.search;
    final cache = widget.lookup;
    final found = await pending;
    if (!mounted || request != widget.search || cache != widget.lookup) return;
    setState(() {
      _index = found;
      if (widget.lines case final request? when cache != null && !widget.sourceChanged) {
        _freeLines = cache.availableLines(request, found);
        // Both elbows locate the middle even if the print is unreadable.
        if (_freeLines.singleOrNull case final IsoUnreadLine line) {
          final part = request.scan.segments.where((s) => s.id == request.id).singleOrNull;
          if (part?.fromId != null && part?.toId != null) {
            _manualLine = line;
            widget.onManual?.call(line);
          }
        }
      }
      _finished = true;
      final search = widget.search;
      _possible = search != null && !widget.sourceChanged &&
              widget.printCheck == IsoPrintCheck.unlocated
          ? widget.lookup?.possibleBox(found, search) : null;
      if (_matched case final box?) _place = _locations.indexOf(box);
    });
  }

  @override
  void didUpdateWidget(ScanPhotoComparison oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.sourceChanged || widget.preview != oldWidget.preview ||
        widget.editOfflineOffset != oldWidget.editOfflineOffset ||
        widget.dimensions.singleOrNull != oldWidget.dimensions.singleOrNull) {
      _corrected = null;
      _leg = 0;
      _seenLegs..clear()..add(0);
    }
    // A linked close-up can turn the same sheet while this view is covered.
    if (widget.initialTurns != oldWidget.initialTurns &&
        widget.initialTurns % 4 != turns) {
      _rotateTo(widget.initialTurns);
    }
    if (widget.search != oldWidget.search || widget.sourceChanged ||
        widget.lookup != oldWidget.lookup || widget.printCheck != oldWidget.printCheck) {
      _possible = null;
      _showPossible = false;
    }
    if (widget.sourceChanged || widget.lines?.id != oldWidget.lines?.id ||
        widget.lookup != oldWidget.lookup || widget.lines?.scan.sourceHash != oldWidget.lines?.scan.sourceHash) {
      _manualLine = null;
    }
    if (widget.printCheck.needsManualLocation) return;
    if (widget.fieldMeasurement != null &&
        widget.fieldMeasurement == oldWidget.fieldMeasurement) {
      return;
    }
    if (widget.trace != oldWidget.trace && widget.lines != null ||
        widget.targetMm != oldWidget.targetMm || _place >= _locations.length) {
      final matched = _matched;
      final prior = _place;
      _place = matched == null ? 0 : _locations.indexOf(matched);
      // Keep zoom when editing the same print. If the fitter had browsed
      // to another occurrence, return to the source before applying edits.
      if (matched != null && oldWidget.trace == _trace) {
        final wasEditing = oldWidget.targetMm != _trace!.mm;
        final originalIndex =
            matched == _estimate ? _printed.length : _printed.indexOf(matched);
        if (wasEditing || prior == originalIndex) return;
      }
      _framed = false;
      // A comparison can also be cancelled from the dimension form.
      // Return to the full drawing so both ends are reachable again.
      if (_locations.isNotEmpty ||
          (widget.lines != null && oldWidget.trace != null && _trace == null)) {
        transform.value = Matrix4.identity();
      }
    }
  }

  List<IsoLinePlace> _freeLines = const [];
  IsoUnreadLine? _manualLine;
  IsoUnreadLine? get _manual {
    if (widget.sourceChanged || widget.trace != null) return null;
    if (widget.savedManual != null) return widget.savedManual;
    return widget.lines != null && _freeLines.contains(_manualLine) ? _manualLine : null;
  }
  bool get _choosing =>
      _freeLines.isNotEmpty &&
      widget.onLine != null &&
      widget.targetMm == null &&
      !widget.sourceChanged;
  void _select(IsoLinePlace? line) {
    if (!_choosing) return;
    FocusManager.instance.primaryFocus?.unfocus();
    transform.value = Matrix4.identity();
    setState(() {
      full = false;
      _framed = false;
      _place = 0;
      _manualLine = line is IsoUnreadLine ? line : null;
    });
    if (scroll.hasClients) scroll.jumpTo(0);
    widget.onManual?.call(_manualLine);
    widget.onLine?.call(line is IsoDimensionTrace ? line : null);
  }

  String _choiceText(IsoLinePlace line) => switch (line) {
    IsoUnreadLine() => tr('Bez odczytu', 'Unreadable'),
    IsoReadingPair() => tr('Dwa odczyty', 'Two readings'),
    IsoDimensionTrace() => '${_number(line.mm)} mm',
  };

  Future<void> _listLines() async {
    final request = widget.lines;
    final chosen = await showOwnerBoundBottomSheet<IsoLinePlace>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(ctx).height * .64,
          ),
          child: ListView(
            shrinkWrap: true,
            padding: const EdgeInsets.all(16),
            children: [
              Text(
                tr('Wybierz linię do sprawdzenia', 'Choose a line to inspect'),
                style: Theme.of(ctx).textTheme.titleMedium,
              ),
              for (final (index, line) in _freeLines.indexed)
                ListTile(
                  key: ValueKey('iso-span-list-$index'),
                  leading: const Icon(Icons.image_search_rounded),
                  title: Text(_choiceText(line)),
                  subtitle: Text(_position(line.label)),
                  onTap: () => Navigator.pop(ctx, line),
                ),
            ],
          ),
        ),
      ),
    );
    if (mounted &&
        chosen != null &&
        widget.lines == request &&
        _freeLines.contains(chosen)) {
      _select(chosen);
    }
  }

  Offset _turnPoint(Offset p) => switch (turns % 4) {
    1 => Offset(1 - p.dy, p.dx),
    2 => Offset(1 - p.dx, 1 - p.dy),
    3 => Offset(p.dy, 1 - p.dx),
    _ => p,
  };

  String _position(Offset point) {
    final p = _turnPoint(point);
    final h = p.dx < .33
        ? tr('lewo', 'left')
        : p.dx > .67
        ? tr('prawo', 'right')
        : tr('środek', 'centre');
    final v = p.dy < .33
        ? tr('góra', 'top')
        : p.dy > .67
        ? tr('dół', 'bottom')
        : tr('środek', 'middle');
    return '$v · $h';
  }

  Widget _pickLines(Widget image, Rect bitmap) {
    final highlights = <Widget>[];
    for (final (index, line) in _freeLines.indexed) {
      final center =
          bitmap.topLeft +
          Offset(line.label.dx * bitmap.width, line.label.dy * bitmap.height);
      final box = switch (line) {
        IsoUnreadLine() => Rect.fromCenter(center: line.label, width: 0, height: 0),
        IsoReadingPair() => widget.lookup?.comparisonBox(_index, line),
        IsoDimensionTrace() => line.match(
            _index?[line.mm] ?? const [], lines: widget.lookup!.lines),
      };
      if (box == null) continue;
      final width = (box.width * bitmap.width + 10).clamp(
        24.0,
        bitmap.width + 24,
      );
      final height = (box.height * bitmap.height + 8).clamp(
        20.0,
        bitmap.height + 20,
      );
      final label = '${_choiceText(line)} · ${_position(line.label)}';
      highlights.add(
        Positioned.fromRect(
          rect: Rect.fromCenter(
            center: center,
            width: width < 44 ? 44 : width,
            height: height < 44 ? 44 : height,
          ),
          child: Semantics(
            label: label,
            button: true,
            child: GestureDetector(
              key: ValueKey('iso-span-tap-$index'),
              behavior: HitTestBehavior.opaque,
              onTap: () => _select(line),
              child: Center(
                child: Container(
                  width: width,
                  height: height,
                  decoration: BoxDecoration(
                    color: line is IsoUnreadLine ? const Color(0xff00685c) : const Color(0x19007065),
                    border: Border.all(
                      color: line is IsoReadingPair
                          ? const Color(0xffa14300) : const Color(0xff00685c),
                      width: 2,
                    ),
                    borderRadius: BorderRadius.circular(5),
                  ),
                  child: line is IsoUnreadLine
                      ? const Icon(Icons.question_mark_rounded, size: 15, color: Colors.white)
                      : null,
                ),
              ),
            ),
          ),
        ),
      );
    }
    return Stack(fit: StackFit.expand, children: [image, ...highlights]);
  }

  Future<void> _chooseNumber() async {
    final index = _index;
    if (index == null || widget.onCandidate == null) return;
    FocusManager.instance.primaryFocus?.unfocus();
    final numbers = index.keys.where((v) => index[v]!.isNotEmpty).toList()
      ..sort();
    final value = await showOwnerBoundBottomSheet<double>(
        context: context,
        isScrollControlled: true,
        builder: (ctx) => SafeArea(
            child: ConstrainedBox(
                constraints: BoxConstraints(
                    maxHeight: MediaQuery.sizeOf(ctx).height * .65),
                child: ListView(
                    shrinkWrap: true,
                    padding: const EdgeInsets.all(16),
                    children: [
                      Text(tr('Liczby na rysunku', 'Numbers on the drawing'),
                          style: Theme.of(ctx).textTheme.titleLarge),
                      const SizedBox(height: 8),
                      Text(tr(
                          'Wybierz liczbę, żeby zobaczyć ją na zdjęciu. Sprawdź jednostkę i oba końce wymiaru przed zapisem.',
                          'Choose a number to see it on the photo. Check the unit and both ends of the dimension before saving.')),
                      const SizedBox(height: 12),
                      Wrap(spacing: 8, runSpacing: 4, children: [
                        for (final n in numbers)
                          ActionChip(
                              key: ValueKey('iso-candidate-$n'),
                              label: Text(localIsoNumber(n)),
                              onPressed: () => Navigator.pop(ctx, n))
                      ])
                    ]))));
    if (value != null && mounted) widget.onCandidate?.call(value);
  }

  String _number(double mm) {
    final value = localIsoNumber(mm);
    return tr(value.replaceAll('.', ','), value);
  }

  // A larger view of the same pixels. Turning this detail never changes the
  // drawing's orientation, marker or chosen run, and never saves a dimension.
  Future<void> _inspectInk(Size original, Rect box,
      {double? alternative}) async {
    final trace = _trace;
    if (trace == null || widget.sourceChanged || !_lineVisible) return;
    final lookup = widget.lookup;
    final entry = widget.targetMm;
    final image = _inkCrop(original, box, enlarged: true);
    final selectable = alternative != null && widget.onCandidate != null;
    final title = tr('Odczyt ze zdjęcia', 'Reading from the photo');
    final turn = tr('Obróć cyfry', 'Rotate digits');
    final close = tr('Zamknij', 'Close');
    final pageRead = lookup?.pageReading(_index, trace);
    final help = pageRead == null
        ? tr('Porównaj podkreślone cyfry ze zdjęciem. Wybierz wymiar lub wpisz go ręcznie po zamknięciu podglądu.',
            'Check the underlined digits against the photo. Choose a reading or close the preview to enter the length manually.')
        : tr('Przy każdym z 4 obrotów arkusza odczytano ${localIsoNumber(pageRead)} mm. Sprawdź cyfry przed wyborem.',
            'All 4 rotations of the sheet read ${localIsoNumber(pageRead)} mm. Check the digits before choosing.');
    final options = [trace.mm, if (alternative != null) alternative];
    var rotation = _flippedInk == box ? 2 : 0;
    final picked = await showOwnerBoundBottomSheet<double>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(ctx).height * .9, maxWidth: 480,
          ),
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(18, 12, 18, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(children: [
                  Expanded(child: Text(title, style: Theme.of(ctx).textTheme.titleMedium)),
                  IconButton(
                    key: const Key('iso-detail-close'),
                    tooltip: close, icon: const Icon(Icons.close),
                    onPressed: () => Navigator.pop(ctx),
                  ),
                ]),
                const SizedBox(height: 8),
                StatefulBuilder(builder: (context, update) => Column(children: [
                  SizedBox(
                    height: 148,
                    width: double.infinity,
                    child: FittedBox(
                      child: RotatedBox(
                        key: const Key('iso-detail-turns'),
                        quarterTurns: rotation, child: image,
                      ),
                    ),
                  ),
                  const SizedBox(height: 8),
                  TextButton.icon(
                    key: const Key('iso-detail-rotate'),
                    label: Text(turn),
                    icon: const Icon(Icons.rotate_90_degrees_ccw_outlined),
                    onPressed: () => update(() => rotation = (rotation + 3) % 4),
                  ),
                ])),
                if (selectable) ...[
                  const SizedBox(height: 6),
                  Text(help, key: const Key('iso-detail-guidance'), textAlign: TextAlign.center),
                  const SizedBox(height: 14),
                  Wrap(
                    alignment: WrapAlignment.center, spacing: 10, runSpacing: 8,
                    children: [
                      for (final (index, mm) in options.indexed)
                        OutlinedButton(
                          key: ValueKey('iso-detail-pick-$index'),
                          onPressed: () => Navigator.pop(ctx, mm),
                          child: isoReadingLabel(ctx, localIsoNumber(mm),
                              localIsoNumber(options[1 - index])),
                        ),
                    ],
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
    if (!mounted || picked == null || !selectable || widget.sourceChanged ||
        lookup != widget.lookup || widget.targetMm != entry || !_lineVisible ||
        _trace?.hash != trace.hash || _trace?.a != trace.a || _trace?.b != trace.b ||
        _trace?.label != trace.label || _trace?.mm != trace.mm ||
        lookup?.alternative(_index, trace) != alternative) {
      return;
    }
    widget.onCandidate?.call(picked);
  }

  Widget _comparisonDetail(IsoDimensionTrace trace, double alternative) {
    final original = raster;
    final box = widget.lookup?.comparisonBox(_index, trace);
    if (box == null || original == null) {
      return Text(tr('Na zdjęciu?', 'On the photo?'),
          textAlign: TextAlign.center, style: Theme.of(context).textTheme.titleSmall);
    }
    return Tooltip(
      message: tr('Powiększ cyfry', 'Enlarge digits'),
      child: InkWell(
        key: const Key('iso-inspect-reading'),
        onTap: () => _inspectInk(original, box, alternative: alternative),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          const Icon(Icons.zoom_in, size: 22),
          const SizedBox(width: 4),
          Flexible(child: _inkCrop(original, box, comparing: true)),
        ]),
      ),
    );
  }

  Widget _inkCrop(Size original, Rect box, {bool comparing = false, bool enlarged = false,
      IsoDotLine? contextLine}) {
    var crop = Rect.fromLTRB(
      box.left * original.width, box.top * original.height,
      box.right * original.width, box.bottom * original.height,
    ).inflate(6).intersect(Offset.zero & original);
    final vertical = crop.height > crop.width;
    var rotation = turns + (vertical && turns.isEven ? 1 : 0);
    // OCR boxes are axis-aligned. For an inclined print the box has
    // large empty corners. Align the original pixels to the witness line
    // while leaving the drawing and its two endpoints untouched.
    final span = _visibleSpan;
    // Keep an aligned dimension's text above its witness line in the
    // thumbnail. This changes neither the photo nor the accepted number.
    // Some sheets use the opposite convention, so a tap flips the crop.
    if (!comparing && !enlarged && turns == 0 && span != null &&
        _trace != null && (_printedMm ?? 0) >= 100) {
      final mid = (span.a + span.b) / 2;
      final delta = box.center - mid;
      final axis = span.b - span.a;
      if (vertical && axis.dy.abs() > 5 * axis.dx.abs() && delta.dx.abs() > .005) {
        rotation = delta.dx > 0 ? 3 : 1;
      } else if (!vertical && axis.dx.abs() > 5 * axis.dy.abs() && delta.dy.abs() > .005) {
        rotation = delta.dy > 0 ? 2 : 0;
      }
    }
    var angle = 0.0;
    var size = crop.size;
    if (span != null && !vertical && ((_printedMm ?? 0) >= 100 || _offline != null) &&
        crop.height > crop.width * .62 && turns % 4 == 0) {
      final direction = Offset((span.b.dx - span.a.dx) * original.width,
          (span.b.dy - span.a.dy) * original.height);
      final slope = (direction.dy / direction.dx).abs();
      if (slope >= .40 && slope <= .84) {
        angle = -(direction.dx < 0 ? -direction : direction).direction;
        size = Size(crop.width * 1.18, crop.width * .63);
      }
    }
    // On a sideways offset, the label can run along a steep diagonal.
    // Read the text above its own extension line, independent of which
    // endpoint was found first. Keep the tap-to-flip for other conventions.
    if (vertical && !comparing && !enlarged && turns == 0 &&
        span != null && _trace != null && (_printedMm ?? 0) >= 100) {
      final d = Offset((span.b.dx - span.a.dx) * original.width,
          (span.b.dy - span.a.dy) * original.height);
      final v = box.center - (span.a + span.b) / 2;
      final side = d.dx * v.dy * original.height - d.dy * v.dx * original.width;
      final slope = (d.dx / d.dy).abs();
      if (slope >= .40 && slope <= .84 && side.abs() > d.distance * 4) {
        rotation = 0;
        angle = -(side < 0 ? d : -d).direction;
        size = Size(crop.height * 1.18, crop.height * .63);
      }
    }
    // When the reader actually saw this strip upright, prefer that
    // direction to the drafting convention. Some drawings put their
    // labels below the line or mix conventions on the same sheet.
    if (span != null && turns == 0 && !widget.sourceChanged &&
        _span(box.center) == span && (_printedMm ?? 0) >= 100) {
      final forward = widget.lookup?.printForward(span, _index);
      if (forward != null) {
        final d = forward ? span.b - span.a : span.a - span.b;
        final pixels = Offset(d.dx * original.width, d.dy * original.height);
        final length = vertical ? crop.height : crop.width;
        final aligned = vertical ? pixels.dy.abs() : pixels.dx.abs();
        // The union of two OCR boxes can be nearly square even when
        // the actual print runs diagonally across it.
        final square = crop.shortestSide > length * .82;
        if (square || aligned > pixels.distance * .72) {
          rotation = 0;
          angle = -pixels.direction;
          size = square ? Size(length * 1.30, length * .78)
              : Size(length * 1.18, length * .70);
        }
      }
    }
    if(contextLine!=null){
      // A context strip only. This is not a detected label or OCR box.
      Offset pixel(Offset p)=>Offset(p.dx*original.width,p.dy*original.height);
      final a=pixel(contextLine.a),b=pixel(contextLine.b);
      final d=b-a;
      final along=d.dx.abs()>d.dy.abs() ? (d.dx>0?d:-d) : (d.dy<0?d:-d);
      angle=-along.direction;
      rotation=0;
      if (_offline?.partial == true) {
        // Enlarge the space between the two arms. The gap in the digits
        // is often invisible when the whole dimension line is scaled down.
        final width = (d.distance * .34).clamp(110.0, 170.0);
        size = Size(width, width * .38);
      } else {
        final height = original.shortestSide * .13;
        size = Size((d.distance * .72).clamp(height * 1.35, height * 3), height);
      }
      final center = _offline?.partial == true && !box.isEmpty
          ? pixel(box.center) : (a + b) / 2;
      crop=Rect.fromCenter(center:center,width:size.width,height:size.height);
    }
    return Semantics(
      label: contextLine==null ? tr('Powiększenie ze zdjęcia', 'Enlarged detail from photo')
          : tr('Fragment linii wymiarowej','Part of the dimension line'),
      child: SizedBox(
        key: contextLine!=null ? const Key('iso-leg-context') : enlarged
            ? const Key('iso-detail-image')
            : comparing
                ? const Key('iso-comparison-detail')
                : const Key('iso-original-detail'),
        height: contextLine!=null ? 52 : enlarged ? 148 : 40,
        width: contextLine!=null ? 168 : enlarged ? 268 : comparing ? 100 : 82,
        child: isoPrintDetail(source: source, original: original, crop: crop,
            size: size, angle: angle, rotation: rotation),
      ),
    );
  }

  Widget _searchStatus() {
    final n = widget.targetMm;
    final value = n == null ? '' : '${_number(n)} mm';
    if (widget.sourceChanged) {
      return _notice(
          'iso-source-changed',
          tr('Inne zdjęcie · sprawdź ręcznie',
              'Different photo · check manually'));
    }
    if (_pendingBox != null) {
      final jump = widget.compareFirst;
      if (jump == null) {
        return _notice('iso-pending-manual',
            tr('Sprawdź wpisany wymiar', 'Check the entered length'));
      }
      return Center(
        child: TextButton.icon(
          key: const Key('iso-compare-first'),
          onPressed: jump.open,
          icon: const Icon(Icons.compare_arrows_rounded),
          label: Text(tr('Porównaj ISO ${jump.number} i wróć',
              'Compare ISO ${jump.number} and return'), textAlign: TextAlign.center),
        ),
      );
    }
    if (_outlet != null) {
      return _notice('iso-outlet-instruction',
          widget.verified?.requiresOutletCheck == true
              ? tr('Możliwe odgałęzienie · sprawdź wymiar',
                  'Possible branch · check dimension')
              : tr('Początek odgałęzienia · wpisz wymiar',
                  'Branch start · enter the dimension'),
          icon: Icons.my_location_outlined);
    }
    if (widget.savedManual != null && _manual != null) {
      return _notice('iso-manual-span', n == null
          ? tr('Wpisz wymiar ręcznie', 'Enter the length manually')
          : tr('Wpisano ręcznie · $value', 'Entered manually · $value'),
          icon: Icons.edit_outlined);
    }
    if (widget.printCheck == IsoPrintCheck.entered) {
      return _notice('iso-manual-value',
          tr('Wpisano ręcznie $value · bez oznaczenia',
              'Entered manually $value · no marker'),
          icon: Icons.edit_outlined);
    }
    if (widget.printCheck == IsoPrintCheck.shared) {
      return _notice('iso-location-unknown', tr(
          'Linia użyta kilka razy · sprawdź oba końce',
          'Line used more than once · check both ends'));
    }
    if (widget.printCheck == IsoPrintCheck.unlocated) {
      if (widget.search?.possibleAngle == true) {
        return _notice('iso-location-unknown', tr(
            'Możliwy kąt (°). Sprawdź długość.',
            'Possible angle (°). Check the length.'));
      }
      if (!_finished && widget.search != null && widget.lookup != null) {
        return _notice('iso-checking-location',
            tr('Szukam linii na zdjęciu…', 'Looking for a dimension line…'),
            icon: Icons.image_search_outlined);
      }
      if (_possible != null) {
        return Center(
          key: const Key('iso-location-unknown'),
          child: TextButton.icon(
            key: ValueKey(_showPossible ? 'iso-hide-possible' : 'iso-preview-possible'),
            onPressed: () {
              transform.value = Matrix4.identity();
              setState(() {
                _framed = false;
                _showPossible = !_showPossible;
              });
            },
            icon: Icon(_showPossible ? Icons.close : Icons.image_search_outlined),
            // Display only the original pixels beside an uncertain
            // witness. Nothing in this crop can populate the input.
            label: _showPossible && raster != null
                ? Row(mainAxisSize: MainAxisSize.min, children: [
                    Flexible(
                      flex: 2,
                      child: Text(tr('Możliwa linia · ukryj', 'Possible line · hide'),
                          textAlign: TextAlign.center),
                    ),
                    const SizedBox(width: 8),
                    Flexible(
                      child: KeyedSubtree(
                        key: const Key('iso-possible-ink'),
                        child: _inkCrop(raster!, _possible!),
                      ),
                    ),
                  ])
                : Text(tr('Pokaż możliwą linię', 'Show possible line'),
                    textAlign: TextAlign.center),
          ),
        );
      }
      return _notice('iso-location-unknown', tr(
          'Brak pewnej linii · sprawdź wymiar ręcznie',
          'Line uncertain · check the dimension manually'));
    }
    if (widget.fieldMeasurement != null) {
      return _notice(
          'iso-field-measurement',
          _lineVisible
              ? tr('Pomiar w terenie · sprawdź oba końce',
                  'Field measurement · check both ends')
              : tr('Brak wymiaru · zmierz na miejscu',
                  'Missing dimension · measure on site'));
    }
    if ((widget.anchoredOnly && _trace == null) ||
        (_finished && _trace != null && _locations.isEmpty)) {
      return _notice(
          'iso-location-unknown',
          tr('Nie ustalono miejsca · sprawdź ręcznie',
              'Location unclear · check manually'));
    }
    if (widget.projection != null && !_editingOriginal) {
      return _notice('offset-photo', tr('$value · Sprawdź oba końce', '$value · Check both ends'),
          icon: Icons.location_on_outlined);
    }
    if (_manual != null && (!_choosing || _freeLines.length == 1)) {
      return _notice('iso-manual-span', n == null
          ? tr('Brak odczytu · wpisz wymiar', 'Unreadable · enter length')
          : tr('Wpisano $value · sprawdź końce', 'Entered $value · check ends'));
    }
    if (_choosing && _trace is! IsoReadingPair) {
      final selected = _trace;
      final choosing = selected == null && _manual == null;
      final title = _manual != null
          ? tr('Sprawdź końce i wpisz wymiar', 'Check ends and enter length')
          : selected == null
          ? (_freeLines.any((l) => l is IsoUnreadLine)
              ? tr('Wybierz linię na zdjęciu', 'Choose a line on the photo')
              : tr('Dotknij liczby w ramce', 'Tap a boxed number'))
          : tr(
              '${_number(selected.mm)} mm · sprawdź końce',
              '${_number(selected.mm)} mm · check ends',
            );
      return Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          const SizedBox(width: 12),
          Flexible(
            child: Text(
              title,
              maxLines: 2,
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.titleSmall,
            ),
          ),
          const SizedBox(width: 6),
          TextButton(
            key: const Key('iso-span-options'),
            onPressed: choosing ? _listLines : () => _select(null),
            child: Text(
              choosing ? tr('Lista', 'List') : tr('Zmień', 'Change'),
            ),
          ),
          const SizedBox(width: 8),
        ],
      );
    }
    // A missing dimension can have two readings on one verified span.
    // Show both without using either as a prefilled or preferred value.
    if (widget.comparingInk && n != null) {
      // Keep both OCR bounds in view until the separate confirmation.
      // Looking up the typed value could jump to another pipe.
      final pair = _trace;
      final box = pair == null ? null : widget.lookup?.comparisonBox(_index, pair);
      final original = raster;
      final other = pair == null ? null : widget.lookup?.alternative(_index, pair);
      if (pair != null && box != null && original != null && other != null &&
          widget.onCandidate != null && _lineVisible && _locations.length == 1) {
        return InkWell(
          key: const Key('iso-inspect-reading'),
          onTap: () => _inspectInk(original, box, alternative: other),
          child: _notice('iso-source-edit',
              tr('Wpisano $value · porównaj', 'Entered $value · compare'),
              icon: Icons.zoom_in, detail: box),
        );
      }
      return _notice('iso-source-edit',
          tr('Wpisano $value · sprawdź na zdjęciu', 'Entered $value · check the photo'),
          detail: box);
    }
    if ((_finished || widget.projection != null) && _editingOriginal && !widget.comparingInk) {
      final read = '${_number(_trace!.mm)} mm';
      return _notice(
          'iso-source-edit',
          n == null
              ? tr('Odczyt $read · sprawdź wymiar',
                  'Reading $read · check dimension')
              : tr('Odczyt $read · wpisano $value',
                  'Reading $read · entered $value'),
          compact: n == null
              ? tr('Sprawdź $read', 'Check $read')
              : tr('Odczyt $read\nWpisano $value', 'Read $read\nEntered $value'),
          // The typed value is also visible in the field below.
          originalLabel: tr('Odczyt $read', 'Read $read'),
          detail: _matched);
    }
    if (_locations.length > 1) return _places();
    final trace = _trace;
    if (widget.printCheck != IsoPrintCheck.none &&
        (widget.dimensionEditor || widget.anchoredOnly) &&
        trace != null &&
        _finished &&
        _lineVisible &&
        _uncertainPrint) {
      if (widget.printCheck == IsoPrintCheck.confirmed) {
        return _notice('iso-confirmed-value',
            tr('Potwierdzono · $value', 'Confirmed · $value'),
            icon: Icons.check_circle_outline);
      }
      final other = widget.lookup?.alternative(_index, trace);
      if (other != null) {
        final first = localIsoNumber(trace.mm);
        final second = localIsoNumber(other);
        // Compare both readings without recommending either. A tap fills
        // the field only. Confirmation is always a separate user action.
        final choose = widget.onCandidate;
        if (choose != null && !full && _locations.length == 1 &&
            MediaQuery.sizeOf(context).width >= 320 &&
            MediaQuery.textScalerOf(context).scale(14) <= 16 &&
            first.length <= 5 && second.length <= 5) {
          Widget choice(String key, String label, double mm) => OutlinedButton(
                key: ValueKey(key),
                onPressed: () => choose(mm),
                style: OutlinedButton.styleFrom(
                    minimumSize: const Size(72, 38),
                    padding: const EdgeInsets.symmetric(horizontal: 8)),
                child: isoReadingLabel(context, label, label == first ? second : first),
              );
          return Row(
            key: const ValueKey('iso-conflicting-values'),
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              const SizedBox(width: 8),
              Flexible(child: _comparisonDetail(trace, other)),
              const SizedBox(width: 8),
              choice('iso-use-reading', first, trace.mm),
              const SizedBox(width: 6),
              choice('iso-use-alternative', second, other),
              const SizedBox(width: 8),
            ],
          );
        }
        final box = widget.lookup?.comparisonBox(_index, trace);
        if (choose != null && _locations.length == 1 && box != null && raster != null) {
          return Center(
            key: const Key('iso-conflicting-values'),
            child: TextButton.icon(
              key: const Key('iso-inspect-reading'),
              icon: const Icon(Icons.zoom_in),
              label: Text(tr('Porównaj odczyty', 'Compare readings')),
              onPressed: () => _inspectInk(raster!, box, alternative: other),
            ),
          );
        }
        return _notice(
            'iso-conflicting-values',
            tr('Sprawdź na zdjęciu · $first czy $second mm?',
                'Check the photo · $first or $second mm?'));
      }
    }
    final found = _locations.isNotEmpty;
    if (widget.comparePlaces && found) {
      return _notice('iso-repeat-warning',
          tr('Powtórzony wymiar · sprawdź odcinek', 'Repeated length · check the run'));
    }
    final canPick = widget.onCandidate != null &&
        _index?.values.any((list) => list.isNotEmpty) == true;
    // Inserting a suggested value is not confirmation. Keep its original
    // print accessible while the fitter checks the endpoints before Save.
    final original = _editorPrint;
    if (!full && original != null && n != null && n == trace?.mm) {
      return _notice('iso-search-status',
          tr('$value · Sprawdź oba końce', '$value · Check both ends'),
          icon: Icons.location_on_outlined, detail: original,
          compact: tr('$value · sprawdź końce', '$value · check ends'),
          originalLabel: tr('Sprawdź $value', 'Check $value'));
    }
    final label = !_finished
        ? tr('Szukam na zdjęciu…', 'Searching photo…')
        : _uncertainPrint
            ? tr('Niepewny odczyt · sprawdź $value',
                'Uncertain reading · check $value')
            : _approximate
                ? tr('$value · Sprawdź odczyt AI', '$value · Check AI reading')
                : _index == null
                    ? tr('Sprawdź na zdjęciu', 'Check the photo')
                    : _lineVisible
                        ? tr('$value · Sprawdź oba końce',
                            '$value · Check both ends')
                        : found
                            ? tr('$value · Sprawdź miejsce',
                                '$value · Check location')
                            : n == null
                                ? tr('Sprawdź wymiar', 'Check dimension')
                                : tr('Nie znaleziono $value',
                                    '$value not found');
    return Row(mainAxisAlignment: MainAxisAlignment.center, children: [
      const SizedBox(width: 12),
      Icon(
          _uncertainPrint || _approximate
              ? Icons.warning_amber_rounded
              : found
                  ? Icons.location_on_outlined
                  : Icons.image_search_outlined,
          size: 20),
      const SizedBox(width: 6),
      Flexible(
          child: Semantics(
              liveRegion: true,
              child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(label,
                      key: const Key('iso-search-status'),
                      style: Theme.of(context).textTheme.titleSmall)))),
      if (canPick && !found)
        TextButton(
            key: const Key('iso-choose-number'),
            onPressed: _chooseNumber,
            child: Text(tr('Wybierz', 'Choose'))),
      const SizedBox(width: 12)
    ]);
  }

  Widget _turnableInk(Rect box, {IsoDotLine? contextLine}) {
    final pixels = _offline?.sourcePrint;
    final image = pixels != null && !widget.sourceChanged && contextLine == null
        ? Image.memory(pixels,
            key: const Key('iso-source-print'),
            height: 40,
            width: 82,
            fit: BoxFit.contain,
            semanticLabel: tr('Cyfry z oryginału', 'Original printed digits'))
        : _inkCrop(raster!, box, contextLine: contextLine);
    final help = tr('Obróć cyfry o 180°', 'Turn digits 180°');
    return Tooltip(
      message: help,
      child: InkWell(
        key: const Key('iso-flip-ink'),
        onTap: () => setState(() => _flippedInk = _flippedInk == box ? null : box),
        child: RotatedBox(
          quarterTurns: _flippedInk == box ? 2 : 0,
          child: image,
        ),
      ),
    );
  }
  Rect? _flippedInk;

  // The actual digits, even for an unchosen pair or a narrow vertical
  // span. Never replace the crop with the OCR result or the edited value.
  Widget _offlineDetail() => Padding(
    key: const Key('iso-offline-ink'),
    padding: const EdgeInsets.only(right: 12),
    child: Center(
      child: SizedBox(
        width: MediaQuery.sizeOf(context).width < 360 ? 64 : 82,
        child: _turnableInk(_offlineLeg?.box ?? _locations[_place],
            contextLine: _offline?.unread == true ? _offline!.span : null),
      ),
    ),
  );

  Widget _notice(String key, String text,
      {IconData icon = Icons.warning_amber_rounded, Rect? detail,
      String? compact, String? originalLabel}) {
    final original = raster;
    final verified = detail != null && original != null && !full &&
        _lineVisible && !widget.sourceChanged &&
        (widget.comparingInk ||
            _printed.contains(detail) && !_uncertainPrint && !_approximate);
    final style = Theme.of(context).textTheme.titleSmall;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: LayoutBuilder(builder: (ctx, constraints) {
        // Keep verified digits visible with enlarged system fonts. Reserve
        // space for the actual warning and both values before adding pixels.
        bool fits(String label, double used) {
          if (constraints.maxWidth <= used) return false;
          final p = TextPainter(
            text: TextSpan(text: label, style: DefaultTextStyle.of(ctx).style.merge(style)),
            textDirection: Directionality.of(ctx),
            textScaler: MediaQuery.textScalerOf(ctx),
            maxLines: 2,
          )..layout(maxWidth: constraints.maxWidth - used);
          final ok = !p.didExceedMaxLines && p.height <= constraints.maxHeight;
          p.dispose();
          return ok;
        }
        final zoom = verified && !widget.comparingInk && _trace != null;
        final row = 26.0 + (zoom ? 48 : 0);
        final withCrop = row + (widget.comparingInk ? 100 : 82) + 8;
        var label = text;
        var showCrop = verified && fits(text, withCrop);
        if (verified && !showCrop && compact != null && fits(compact, withCrop)) {
          label = compact;
          showCrop = true;
        }
        if (verified && !showCrop && originalLabel != null && fits(originalLabel, withCrop)) {
          label = originalLabel;
          showCrop = true;
        }
        if (!showCrop && compact != null && !fits(text, row)) {
          label = fits(compact, row) ? compact : originalLabel ?? compact;
        }
        return Row(mainAxisAlignment: MainAxisAlignment.center, children: [
          if (zoom)
            IconButton(
              key: const Key('iso-enlarge-reading'),
              tooltip: tr('Powiększ cyfry', 'Enlarge digits'),
              onPressed: () => _inspectInk(original, detail),
              icon: const Icon(Icons.zoom_in),
            ),
          if (showCrop && detail != null && original != null) ...[
            if (widget.comparingInk)
              _inkCrop(original, detail, comparing: true)
            else
              _turnableInk(detail),
            const SizedBox(width: 8),
          ],
          Icon(icon, size: 20),
          const SizedBox(width: 6),
          Flexible(child: Semantics(
            liveRegion: true,
            child: Text(label, key: ValueKey(key), semanticsLabel: text,
                maxLines: 2, textAlign: TextAlign.center, style: style),
          )),
        ]);
      }),
    );
  }

  PreferredSizeWidget? get _searchBar {
    if (widget.lookup == null && widget.projection == null && !widget.sourceChanged && !widget.anchoredOnly &&
        !widget.printCheck.needsManualLocation) {
      return null;
    }
    // Two lines of a warning must fit above the drawing at larger text sizes.
    final scaled = MediaQuery.textScalerOf(context).scale(14);
    final height = (scaled * 3 + 6).clamp(48.0, 100.0);
    return PreferredSize(
        preferredSize: Size.fromHeight(height),
        child: SizedBox(height: height, child: _searchStatus()));
  }

  @override
  void initState() {
    super.initState();
    stream.addListener(measure);
  }

  // Keep the same point on the contained photo at the centre, even when
  // changing orientation, opening the keyboard or leaving full screen.
  void trackViewport(Size size) {
    final previous = viewport;
    viewport = size;
    if (previous == null ||
        previous == size ||
        previous.isEmpty ||
        size.isEmpty) {
      return;
    }
    final scale = transform.value.getMaxScaleOnAxis();
    if (scale <= 1) return;
    final image = (turns.isOdd ? raster?.flipped : raster) ?? previous;
    final before = applyBoxFit(BoxFit.contain, image, previous).destination;
    final after = applyBoxFit(BoxFit.contain, image, size).destination;
    final delta = transform.toScene(previous.center(Offset.zero)) -
        previous.center(Offset.zero);
    final target =
        size.center(Offset.zero) + delta * (after.width / before.width);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && viewport == size) centre(size, target, scale);
    });
  }

  @override
  void dispose() {
    stream.removeListener(measure);
    scroll.dispose();
    transform.dispose();
    super.dispose();
  }

  String tr(String pl, String en) => context.tr(pl: pl, en: en);

  void _rotateTo(int value) {
    final focusAgain = _hasFocus &&
        transform.value.getMaxScaleOnAxis() > 1;
    transform.value = Matrix4.identity();
    _framed = !focusAgain;
    turns = value % 4;
  }

  void expand() {
    FocusManager.instance.primaryFocus?.unfocus();
    // A tall span fitted in full screen can lose both dots when the
    // editor returns. Reframe it without changing the selected occurrence.
    if (widget.dimensionEditor && (full && _lineVisible || _angleBox != null) &&
        transform.value.getMaxScaleOnAxis() > 1) {
      transform.value = Matrix4.identity();
      _framed = false;
    }
    setState(() => full = !full);
  }

  void zoom(Size size, double factor) {
    final matrix = transform.value;
    final old = matrix.getMaxScaleOnAxis();
    final scale = (old * factor).clamp(1.0, 12.0);
    final anchor = transform.toScene(size.center(Offset.zero));
    centre(size, anchor, scale);
  }

  void centre(Size size, Offset anchor, double scale) {
    double offset(double focus, double extent) =>
        (extent / 2 - focus * scale).clamp(extent * (1 - scale), 0.0);
    transform.value = Matrix4.identity()
      ..setEntry(0, 0, scale)
      ..setEntry(1, 1, scale)
      ..setEntry(2, 2, scale)
      ..setEntry(0, 3, offset(anchor.dx, size.width))
      ..setEntry(1, 3, offset(anchor.dy, size.height));
  }

  bool _framed = false;
  late int _place =
      widget.initialPlace >= 0 && widget.initialPlace < _locations.length
          ? widget.initialPlace
          : 0;

  void _moveTo(int next) {
    if (next < 0 || next >= _locations.length) return;
    _leg=0;
    _seenLegs..clear()..add(0);
    // When comparing on the whole sheet, move only the marker.
    final keepFit = _framed && transform.value.getMaxScaleOnAxis() == 1;
    transform.value = Matrix4.identity();
    setState(() {
      _place = next;
      _framed = keepFit;
    });
  }

  Widget _places() {
    final count = _locations.length;
    final caption = widget.comparePlaces
        ? tr('Możliwe miejsce', 'Possible match')
        : _returnPlace != null
        ? tr('Inne miejsce ·', 'Other location ·')
        : widget.targetMm == null
            ? widget.dimensionLabel
            : _approximate
                ? tr('${localIsoNumber(widget.targetMm!)} mm · wskazanie AI',
                    '${localIsoNumber(widget.targetMm!)} mm · AI match')
                : _lineVisible
                    ? tr('${localIsoNumber(widget.targetMm!)} mm · linia',
                        '${localIsoNumber(widget.targetMm!)} mm · line')
                    : tr('${localIsoNumber(widget.targetMm!)} mm · miejsce',
                        '${localIsoNumber(widget.targetMm!)} mm · location');
    final label = tr('${_place + 1} z $count', '${_place + 1} of $count');
    return Center(
      heightFactor: 1,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: Row(children: [
          IconButton(
            key: const Key('iso-previous-place'),
            tooltip: tr('Poprzednie miejsce', 'Previous location'),
            onPressed: _place == 0 ? null : () => _moveTo(_place - 1),
            icon: const Icon(Icons.chevron_left),
          ),
          Expanded(
            child: Semantics(
              liveRegion: true,
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                    widget.lookup == null
                        ? '$caption  ·  $label'
                        : '$caption $label',
                    style: Theme.of(context).textTheme.titleMedium),
              ),
            ),
          ),
          IconButton(
            key: const Key('iso-next-place'),
            tooltip: tr('Następne miejsce', 'Next location'),
            onPressed: _place == count - 1 ? null : () => _moveTo(_place + 1),
            icon: const Icon(Icons.chevron_right),
          ),
        ]),
      ),
    );
  }

  final _marker = GlobalKey(), _window = GlobalKey();

  IsoDimensionTrace? _choice(Rect box) {
    final span = _span(box.center);
    if (span == null || widget.lookup?.pipeFor(span, _index) == null) return null;
    return widget.bookmark?.options.where((t) =>
        t.label == box.center && t.a == span.a && t.b == span.b &&
        t.mm == widget.targetMm).singleOrNull;
  }

  void _pin(int shown) {
    if (shown != _place || ModalRoute.of(context)?.isCurrent != true) return;
    final marker = _marker.currentContext?.findRenderObject();
    final window = _window.currentContext?.findRenderObject();
    if (marker is! RenderBox ||
        window is! RenderBox ||
        !marker.hasSize ||
        !window.hasSize) {
      return;
    }
    final center =
        marker.localToGlobal(marker.size.center(Offset.zero), ancestor: window);
    // After panning away the user may be looking at a different occurrence.
    // Bring back the highlighted one and require a fresh tap in that case.
    if (!window.size.contains(center)) {
      transform.value = Matrix4.identity();
      setState(() => _framed = false);
      return;
    }
    if (widget.bookmark case final bookmark?) {
      final choice = _choice(_locations[shown]);
      if (choice != null) bookmark.select(choice);
      return;
    }
    Navigator.of(context).pop(_locations[shown]);
  }

  Widget _markedPhoto(Widget image, Size size) {
    final warning = _angleBox;
    final outlet = _outlet;
    final manual = _manual;
    final detail = _offline;
    final fragment = detail != null && detail.partial &&
        _locations[_place] != detail.lineBounds;
    final blank = _offlineLeg?.box==Rect.zero ? _offlineLeg!.span
        : detail != null && detail.unread && !fragment ? detail.span : null;
    final focus = blank != null
        ? Rect.fromCenter(center:(blank.a+blank.b)/2,width:.002,height:.002)
        : manual != null
        ? Rect.fromCenter(center: manual.label, width: .025, height: .025)
        : outlet != null
        ? Rect.fromPoints(outlet.a, outlet.b).inflate(.09)
        : warning ?? _offlineLeg?.box ?? (_locations.isEmpty ? null : _locations[_place]);
    final original = raster;
    if (original == null || size.isEmpty) return image;
    // The marker rotates and scales with the photo, including its letterbox.
    final frame = turns.isOdd ? size.flipped : size;
    final bitmap = Alignment.center.inscribe(
        applyBoxFit(BoxFit.contain, original, frame).destination,
        Offset.zero & frame);
    if (outlet == null && manual == null && _choosing && _trace == null) return _pickLines(image,bitmap);
    if (focus == null) return image;
    final box = Rect.fromLTWH(
        bitmap.left + focus.left * bitmap.width,
        bitmap.top + focus.top * bitmap.height,
        focus.width * bitmap.width,
        focus.height * bitmap.height);
    final trace = manual?.span ?? (warning == null ? _visibleSpan : null);
    Offset project(Offset p) =>
        bitmap.topLeft + Offset(bitmap.width * p.dx, bitmap.height * p.dy);
    final pipe = trace == null || _showPossible || widget.sourceChanged
        ? null : manual?.location.pipe ?? _offline?.pipe ?? widget.lookup?.pipeFor(trace, _index);
    final pair = pipe == null ? null : (a: project(pipe.a), b: project(pipe.b));
    final label = manual == null && blank == null ? box : Rect.zero;
    var span = trace == null
        ? box
        : box
            .expandToInclude(
                Rect.fromPoints(project(trace.a), project(trace.b)))
            .inflate(7);
    if (pair != null) {
      span = span.expandToInclude(Rect.fromPoints(pair.a, pair.b).inflate(6));
    }
    if (!_framed && !box.isEmpty) {
      final turn = turns, place = _place, leg = _leg;
      _framed = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted ||
            viewport != size ||
            turns != turn ||
            _place != place || _leg != leg ||
            !_hasFocus ||
            transform.value.getMaxScaleOnAxis() != 1) {
          return;
        }
        final screenSpan = turn.isOdd ? span.size.flipped : span.size;
        // For long dimensions leave space for the fitting IDs beyond the
        // witness lines. Keep short numbers large enough to read.
        final factor = outlet != null ? .42 : trace == null
            ? .24
            : widget.photoOnly && size.height > size.width
                ? .66
                : screenSpan.width > size.width * .48
                    ? .74
                    : .84;
        // The sampled stroke marks only a start. Keep its surrounding
        // branches and their printed numbers visible for identification.
        // A locked review with both endpoints and the original print
        // can fill the viewport with this run instead of a third of the sheet.
        final lockedRun = widget.photoOnly && !widget.allowPin &&
            _locations.length == 1 && detail?.sourcePrint != null &&
            !detail!.unread && !detail.isOffset && !detail.partial;
        final compact = detail != null && pair != null && trace != null &&
            (lockedRun || (trace.a - trace.b).distance < .04);
        final maxZoom = outlet != null ? 1.48 : compact ? 11.0
            : trace != null && widget.photoOnly
            ? (size.width / ((turn.isOdd ? bitmap.height : bitmap.width) * .30))
                .clamp(1.0, 7.0)
            : 7.0;
        // An unassigned span needs context on both sides, including the
        // fitting and the extension lines that lead to the pipe.
        final contextNeeded = _showPossible ||
            (widget.dimensionEditor && (_printed.length > 1 ||
                (turn.isOdd && trace != null && original.height > original.width)));
        // Keep enough of the surrounding pipe visible to identify the leg.
        final framedWidth = size.width *
            (warning != null ? .17 : pair != null ? .85 : _showPossible ? .76 : contextNeeded ? .54 : factor);
        final framedHeight = size.height *
            (warning != null ? .32 : pair != null ? .84 : _showPossible ? .80 : contextNeeded ? .58 : .8);
        final scale = (framedWidth / screenSpan.width).clamp(
            1.0, (framedHeight / screenSpan.height).clamp(1.0, maxZoom));
        final p = span.center;
        final anchor = switch (turn) {
          1 => Offset(frame.height - p.dy, p.dx),
          2 => Offset(frame.width - p.dx, frame.height - p.dy),
          3 => Offset(p.dy, frame.width - p.dx),
          _ => p,
        };
        centre(size, anchor, scale);
      });
    }
    if (outlet != null) {
      return Stack(fit: StackFit.expand, children: [
        image,
        IgnorePointer(child: CustomPaint(
          key: const Key('iso-outlet-origin'),
          painter: _OutletOriginPainter(project(outlet.a), project(outlet.b)),
        )),
      ]);
    }
    return Stack(fit: StackFit.expand, children: [
      image,
      if (trace != null && pair != null)
        IgnorePointer(
            child: CustomPaint(
                key: const Key('iso-pipe-line'),
                painter: _PipeSpanPainter(project(trace.a), project(trace.b), pair, label,
                    transform: transform, connect: _offlineLeg == null))),
      if (trace != null)
        IgnorePointer(
            child: CustomPaint(
                key: const Key('iso-witness-line'),
                painter: _DimensionLinePainter(project(trace.a),
                    project(trace.b), blank == null ? label :
                        Rect.fromPoints(project(Offset.lerp(blank.a,blank.b,.28)!),
                            project(Offset.lerp(blank.a,blank.b,.72)!)), _annotationColor, transform))),
      if (manual == null && blank == null)
        IgnorePointer(
          child: AnimatedBuilder(
            animation: transform,
            builder: (_, __) {
              // Keep the frame outside the digits without hiding the
              // two arrow tips when zooming a short dimension.
              final scale = transform.value.getMaxScaleOnAxis().clamp(1.0, 12.0);
              final pad = _labelPadding(scale);
              return Stack(clipBehavior: Clip.none, children: [
                Positioned.fromRect(
                  rect: box.inflate(pad),
                  child: Container(
                    key: warning == null
                        ? const Key('iso-box')
                        : const Key('iso-angle-box'),
                    decoration: BoxDecoration(
                      border: Border.all(color: Colors.white, width: pad * .25),
                      borderRadius: BorderRadius.circular(pad),
                    ),
                    child: DecoratedBox(
                      key: _marker,
                      decoration: BoxDecoration(
                        border: Border.all(
                            color: warning == null
                                ? _annotationColor
                                : const Color(0xffa64c00),
                            width: pad * (warning == null ? .4 : .32)),
                        borderRadius: BorderRadius.circular(pad * .7),
                      ),
                    ),
                  ),
                )
              ]);
            },
          ),
        )
    ]);
  }

  Widget sheet(Size size) {
    final image = Image(
        image: source,
        fit: BoxFit.contain,
        semanticLabel: _contrast
            ? tr('Izometria ze wzmocnionym drukiem', 'Enhanced isometric')
            : tr('Zdjęcie izometrii', 'Original isometric'),
        // Only the decoded frame is filtered. OCR, the original file and
        // overlay colours stay independent of this temporary viewing aid.
        frameBuilder: (context, child, frame, _) {
          if (!_contrast || frame == null) return child;
          return ColorFiltered(
              key: const Key('iso-print-filter'),
              colorFilter: const ColorFilter.matrix([
                3, 0, 0, 0, -490, // red
                0, 3, 0, 0, -490, // green
                0, 0, 3, 0, -490, // blue
                0, 0, 0, 1, 0, // keep alpha
              ]),
              child: child);
        },
        errorBuilder: (_, error, stack) => Center(
            child: SingleChildScrollView(
                padding: const EdgeInsets.all(12),
                child: Text(
                    tr('Nie udało się otworzyć zdjęcia. Porównaj wymiar z oryginałem.',
                        'Could not open the photo. Check the original drawing.'),
                    textAlign: TextAlign.center))));
    final viewer = InteractiveViewer(
      key: const Key('iso-source-viewport'),
      transformationController: transform,
      minScale: widget.photoOnly ? 1 : .8,
      maxScale: 12,
      child: SizedBox.expand(
        child: RotatedBox(
            key: const Key('iso-preview-rotation'),
            quarterTurns: turns,
            child: _markedPhoto(image, size)),
      ),
    );
    if (!widget.photoOnly) return viewer;
    return GestureDetector(
      onDoubleTapDown: (tap) => detail = tap.localPosition,
      onDoubleTap: () {
        final scale = transform.value.getMaxScaleOnAxis();
        if (scale > 1) {
          transform.value = Matrix4.identity();
        } else {
          centre(
              size, transform.toScene(detail ?? size.center(Offset.zero)), 4);
        }
      },
      child: viewer,
    );
  }

  // Keep the rotate and full-screen controls visible on a 320 dp phone.
  Widget _toolbar(double width, List<Widget> buttons) {
    if (width >= buttons.length * 44 && width < buttons.length * 48) {
      return SizedBox(height: 48, child: Row(children: [
        for (final button in buttons) Expanded(child: button),
      ]));
    }
    final row = Row(
        mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: buttons);
    return SizedBox(
        height: 48,
        child: width < buttons.length * 48
            ? SingleChildScrollView(
                scrollDirection: Axis.horizontal, child: row)
            : row);
  }

  Widget drawing() {
    final colors = Theme.of(context).colorScheme;
    return Material(
        color: colors.surfaceContainerLow,
        child: LayoutBuilder(builder: (context, box) {
          final size = Size(box.maxWidth, box.maxHeight - 48);
          trackViewport(size);
          return Column(children: [
            Expanded(child: ClipRect(key: _window, child: sheet(size))),
            _toolbar(size.width, [
              IconButton(
                  key: const Key('iso-minus'),
                  tooltip: tr('Oddal', 'Zoom out'),
                  onPressed: () => zoom(size, .5),
                  icon: const Icon(Icons.zoom_out)),
              IconButton(
                  key: const Key('iso-plus'),
                  tooltip: tr('Przybliż', 'Zoom in'),
                  onPressed: () => zoom(size, 2),
                  icon: const Icon(Icons.zoom_in)),
              IconButton(
                  key: const Key('iso-fit'),
                  tooltip: tr('Cały rysunek', 'Fit drawing'),
                  onPressed: () => transform.value = Matrix4.identity(),
                  icon: const Icon(Icons.fit_screen_outlined)),
              if (_hasFocus && size.width >= 240)
                IconButton(
                    key: const Key('iso-locate'),
                    tooltip: _angleBox == null
                        ? tr('Pokaż wymiar', 'Locate dimension')
                        : tr('Pokaż możliwy kąt', 'Locate possible angle'),
                    onPressed: () {
                      transform.value = Matrix4.identity();
                      setState(() => _framed = false);
                    },
                    icon: const Icon(Icons.my_location)),
              IconButton(
                  key: const Key('iso-contrast'),
                  isSelected: _contrast,
                  tooltip: _contrast
                      ? tr('Pokaż oryginał', 'Show original')
                      : tr('Wzmocnij druk', 'Enhance print'),
                  style: _contrast
                      ? IconButton.styleFrom(
                          backgroundColor: colors.primary,
                          foregroundColor: colors.onPrimary)
                      : null,
                  onPressed: () => setState(() => _contrast = !_contrast),
                  icon: const Icon(Icons.contrast)),
              IconButton(
                  key: const Key('iso-preview-turn'),
                  tooltip: tr('Obróć widok w lewo', 'Rotate view left'),
                  onPressed: () {
                    setState(() => _rotateTo(turns + 3));
                    widget.onPreviewTurn?.call(turns);
                  },
                  icon: const Icon(Icons.rotate_90_degrees_ccw_outlined),
                ),
              if (!widget.photoOnly)
                IconButton(
                    key: const Key('iso-full'),
                    tooltip: full
                        ? (widget.preview == null || widget.dimensionEditor
                            ? tr('Wróć do wymiaru', 'Back to dimension')
                            : tr('Wróć do porównania', 'Back to comparison'))
                        : tr('Pełny ekran', 'Full screen'),
                    onPressed: expand,
                    icon:
                        Icon(full ? Icons.fullscreen_exit : Icons.fullscreen)),
            ])
          ]);
        }));
  }

  Widget _shortcuts() {
    // Relative positions follow the visible photo even after a quarter turn.
    final items = _freeLines.toList();
    double x(IsoLinePlace t) => _turnPoint(t.label).dx;
    double y(IsoLinePlace t) => _turnPoint(t.label).dy;
    final horizontal =
        (x(items.first) - x(items.last)).abs() >=
        (y(items.first) - y(items.last)).abs();
    items.sort(
      (a, b) => horizontal ? x(a).compareTo(x(b)) : y(a).compareTo(y(b)),
    );
    Widget button(int i) {
      final item = items[i];
      final side = items.length == 1
          ? tr('Pokaż linię', 'Show line')
          : horizontal
          ? (i == 0 ? tr('Po lewej', 'Left') : tr('Po prawej', 'Right'))
          : (i == 0 ? tr('U góry', 'Top') : tr('Na dole', 'Bottom'));
      return FilledButton.tonal(
        key: ValueKey('iso-span-quick-$i'),
        style: FilledButton.styleFrom(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
          minimumSize: const Size(0, 52),
        ),
        onPressed: () => _select(item),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              _choiceText(item),
              textAlign: TextAlign.center,
              style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16),
            ),
            Text(
              side,
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 12),
            ),
          ],
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Row(
        children: [
          Expanded(child: button(0)),
          if (items.length == 2) ...[
            const SizedBox(width: 8),
            Expanded(child: button(1)),
          ],
        ],
      ),
    );
  }

  Widget _fields(BoxConstraints panel) {
    if (_returnPlace case final original?) {
      final mm = localIsoNumber(_trace!.mm);
      final theme = Theme.of(context);
      return SingleChildScrollView(
        key: const Key('iso-other-print'),
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(tr('Inne oznaczenie $mm mm', 'Another $mm mm mark'),
                style: theme.textTheme.titleMedium
                    ?.copyWith(fontWeight: FontWeight.w700)),
            const SizedBox(height: 8),
            Text(tr(
                'Przed zapisem wróć do wymiaru tego odcinka i sprawdź oba końce linii.',
                'Return to this segment’s dimension and check both ends of the line before saving.')),
            const SizedBox(height: 16),
            FilledButton.icon(
              key: const Key('iso-return-to-print'),
              icon: const Icon(Icons.my_location),
              onPressed: () => _moveTo(original),
              label: Text(tr('Wróć do wymiaru', 'Return to dimension')),
            ),
            const SizedBox(height: 6),
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(tr('Anuluj', 'Cancel')),
            ),
          ],
        ),
      );
    }
    final editing = widget.dimensionEditor && MediaQuery.viewInsetsOf(context).bottom > 0;
    final pinActions = widget.dimensionEditor &&
        panel.maxHeight >= (editing ? 170 : 236) &&
        panel.maxWidth >= 294 &&
        MediaQuery.textScalerOf(context).scale(14) <= 23;
    final buttons = Wrap(
        alignment: WrapAlignment.end,
        spacing: 10,
        runSpacing: 6,
        children: widget.actions);
    final content = SingleChildScrollView(
        controller: scroll,
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        padding: editing && pinActions
            ? const EdgeInsets.fromLTRB(16, 10, 16, 6)
            : EdgeInsets.fromLTRB(16, 18, 16, pinActions ? 12 : 24),
        child:
            Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          if (_choosing && _manual == null && _trace == null && !editing && _freeLines.length <= 2)
            _shortcuts(),
          if (_offline case final w? when w.isOffset && raster!=null) ...[
            _offsetPanel(w),
            const SizedBox(height:12),
          ],
          KeyedSubtree(key: const ValueKey('iso-editor-inputs'), child: widget.fields),
          if (!pinActions) ...[const SizedBox(height: 12), buttons],
        ]));
    // Keep the editable subtree mounted while IME animation changes the
    // available height. Replacing the scroll view loses the input connection
    // just as a small Android keyboard starts opening.
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Expanded(child: content),
      if (pinActions) ...[
        const Divider(height: 1),
        Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
            child: buttons),
      ],
    ]);
  }

  @override
  Widget build(BuildContext context) {
    if (widget.photoOnly) {
      final shown = _place;
      return Scaffold(
        resizeToAvoidBottomInset: !widget.editOfflineOffset && !widget.enterOfflineLength,
        appBar: workshopAppBar(context,
            title: Text(widget.title), bottom: _searchBar,
            actions: [
              if (raster != null && _offline != null && _offlineLeg?.box!=Rect.zero) _offlineDetail(),
            ]),
        body: SafeArea(
          child: Column(children: [
            if (widget.lookup == null && _locations.length > 1) _places(),
            Expanded(child: drawing()),
            if (widget.bookmark case final bookmark? when !widget.sourceChanged &&
                (bookmark.pinned || _lineVisible)) ...[
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 6, 12, 0),
                child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                  Flexible(child: Text(bookmark.route.$1, maxLines: 1,
                      overflow: TextOverflow.ellipsis, style: Theme.of(context).textTheme.labelLarge)),
                  const Padding(padding: EdgeInsets.symmetric(horizontal: 6),
                      child: Icon(Icons.arrow_forward_rounded, size: 16)),
                  Flexible(child: Text(bookmark.route.$2, maxLines: 1,
                      overflow: TextOverflow.ellipsis, style: Theme.of(context).textTheme.labelLarge)),
                ]),
              ),
              if (bookmark.pinned)
                TextButton.icon(
                  key: const Key('iso-unlink-place'),
                  onPressed: () => bookmark.select(null),
                  icon: const Icon(Icons.link_off),
                  label: Text(tr('Odłącz oznaczenie', 'Unlink marker')),
                )
              else
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: FilledButton.icon(
                    key: const Key('iso-link-place'),
                    onPressed: () => _pin(shown),
                    icon: const Icon(Icons.link),
                    label: Text(tr('Przypisz do odcinka', 'Link to run')),
                  ),
                ),
            ],
            if (widget.editLine != null && !widget.sourceChanged)
              TextButton.icon(
                key: const Key('iso-edit-photo-link'),
                onPressed: widget.editLine,
                icon: const Icon(Icons.edit_outlined, size: 18),
                label: Text(tr('Popraw przypisanie', 'Edit assignment')),
              ),
            if (_offline case final w? when w.isOffset && raster!=null)
              ConstrainedBox(
                constraints:BoxConstraints(maxHeight:MediaQuery.sizeOf(context).height*.42),
                child:SingleChildScrollView(child:Padding(
                  padding: const EdgeInsets.fromLTRB(8,4,8,8),
                  child:_offsetPanel(w,selecting:widget.editOfflineOffset),
                )),
              )
            else if ((widget.enterOfflineLength || widget.offlineReadings.isNotEmpty) && _offline != null && raster != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 6, 12, 10),
                child: Column(children: [
                  Text(_offline!.partial
                      ? tr('Może brakować cyfry. Sprawdź cały wymiar na oryginale.',
                          'A digit may be missing. Check the full dimension on the original.')
                      : widget.offlineReadings.isEmpty
                      ? tr('Sprawdź wymiar między kółkami', 'Check the dimension between the circles')
                      : widget.offlineReadings.length == 1
                      ? tr('Sprawdź oba końce wymiaru', 'Check both dimension ends')
                      : tr('Którą liczbę widzisz na rysunku?', 'Which number is on the drawing?'),
                      textAlign: TextAlign.center, style:Theme.of(context).textTheme.titleSmall),
                  const SizedBox(height:4),
                  Wrap(spacing:10, alignment:WrapAlignment.center,children:[
                    for (final (i, mm) in widget.offlineReadings.indexed)
                      if (widget.offlineReadings.length > 1)
                        OutlinedButton(
                          key: ValueKey('iso-use-${localIsoNumber(mm)}'),
                          onPressed: () => Navigator.pop(context, mm),
                          child: widget.offlineReadings.length == 2
                              ? isoReadingLabel(context, localIsoNumber(mm),
                                  localIsoNumber(widget.offlineReadings[1 - i]))
                              : Text('${localIsoNumber(mm)} mm'))
                      else
                        FilledButton(
                          key: ValueKey('iso-use-${localIsoNumber(mm)}'),
                          onPressed: () => Navigator.pop(context, mm),
                          child: Text('${localIsoNumber(mm)} mm')),
                    if (widget.enterOfflineLength && widget.offlineReadings.isEmpty)
                      FilledButton.icon(
                          key: const Key('iso-enter-line'),
                          onPressed: _enterLength,
                          icon: const Icon(Icons.edit_outlined),
                          label: Text(tr('Wpisz wymiar', 'Enter length')))
                    else if (widget.enterOfflineLength)
                      TextButton(
                          key: const Key('iso-enter-line'),
                          onPressed: _enterLength,
                          child: Text(tr('Inna wartość', 'Other value'))),
                  ]),
                ]),
              ),
            if (widget.allowPin && _locations.isNotEmpty && raster != null)
              Padding(
                padding: const EdgeInsets.all(8),
                child: FilledButton.icon(
                  key: const Key('iso-pin-place'),
                  onPressed: () => _pin(shown),
                  icon: const Icon(Icons.push_pin_outlined),
                  label: Text(tr('Przypnij miejsce', 'Pin location')),
                ),
              ),
          ]),
        ),
      );
    }
    final media = MediaQuery.of(context);
    final keyboard = media.viewInsets.bottom > 0;
    final typingPrint = keyboard && media.size.width >= 300 && raster != null
        ? _editorPrint
        : null;
    final ends = widget.routeEnds;
    // The extra print belongs to another position, even when its length
    // is identical. Never label it with the edited run's ID or endpoints.
    final comparingMm = _returnPlace == null ? null : localIsoNumber(_trace!.mm);
    final text = Theme.of(context).textTheme;
    return PopScope<Object?>(
        canPop: !full,
        onPopInvokedWithResult: (popped, _) {
          if (!popped && full) expand();
        },
        child: Scaffold(
            appBar: workshopAppBar(context,
                title: comparingMm != null
                    ? FittedBox(fit: BoxFit.scaleDown,
                        child: Text(tr('Porównanie · $comparingMm mm', 'Compare · $comparingMm mm'),
                            style: text.titleMedium))
                    : keyboard && _showPossible
                    ? FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(widget.title, style: text.titleSmall),
                              Text(tr('Sprawdź oba końce', 'Check both ends'),
                                  style: text.labelMedium),
                            ]))
                    : ends != null && widget.dimensionEditor && !widget.sourceChanged
                        ? Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                            Flexible(
                              child: FittedBox(fit: BoxFit.scaleDown,
                                  child: Text(widget.title, style: text.titleMedium)),
                            ),
                            Flexible(
                              child: ends.$1.length + ends.$2.length <= 24
                                  ? FittedBox(fit: BoxFit.scaleDown,
                                      child: Row(mainAxisSize: MainAxisSize.min, children: [
                                        Text(ends.$1, style: text.labelLarge),
                                        const Padding(padding: EdgeInsets.symmetric(horizontal: 6),
                                            child: Icon(Icons.arrow_forward, size: 15)),
                                        Text(ends.$2, style: text.labelLarge),
                                      ]))
                                  : Tooltip(message: '${ends.$1} → ${ends.$2}',
                                      child: Row(mainAxisSize: MainAxisSize.min, children: [
                                        Flexible(child: Text(ends.$1, maxLines: 1,
                                            overflow: TextOverflow.ellipsis, style: text.labelLarge)),
                                        const Icon(Icons.arrow_forward, size: 15),
                                        Flexible(child: Text(ends.$2, maxLines: 1,
                                            overflow: TextOverflow.ellipsis, style: text.labelLarge)),
                                      ])),
                            ),
                          ])
                    : keyboard && widget.dimensionEditor
                        ? FittedBox(
                            fit: BoxFit.scaleDown,
                            alignment: AlignmentDirectional.centerStart,
                            child: Text(widget.title, style: Theme.of(context).textTheme.titleMedium))
                        : Text(widget.title),
                bottom: keyboard && !widget.sourceChanged ? null : _searchBar,
                leading: full ? BackButton(onPressed: expand) : null,
                actions: [
                  if (raster != null && _offline != null && _offlineLeg?.box!=Rect.zero && typingPrint == null &&
                      (!keyboard || media.size.width >= 360))
                    _offlineDetail(),
                  // On small phones the keyboard covers the photo. Keep
                  // the disputed digits in sight while the fitter types.
                  if (keyboard && _showPossible && _possible != null &&
                      !widget.sourceChanged && raster != null && media.size.width >= 300)
                    SizedBox(
                      key: const Key('iso-possible-keyboard-ink'),
                      width: media.size.width < 360 ? 60 : 82,
                      child: _inkCrop(raster!, _possible!),
                    ),
                  if (typingPrint != null)
                    SizedBox(
                      key: const Key('iso-source-keyboard-ink'),
                      width: media.size.width < 360 ? 60 : 82,
                      child: _turnableInk(typingPrint),
                    ),
                  if (keyboard)
                    IconButton(
                        icon: const Icon(Icons.keyboard_hide_outlined),
                        tooltip: tr('Schowaj klawiaturę', 'Hide keyboard'),
                        onPressed: () =>
                            FocusManager.instance.primaryFocus?.unfocus())
                ]),
            body: SafeArea(child: LayoutBuilder(builder: (context, box) {
              final wide = box.maxWidth >= 720 ||
                  (box.maxWidth >= 510 && box.maxHeight < 350 && !keyboard);
              final showPhoto =
                  (widget.preview != null && !widget.dimensionEditor) ||
                      full ||
                      box.maxHeight >= (wide ? 160 : keyboard && widget.dimensionEditor ? 380 : 290);
              // Leave room for both operator rows above the fixed Save bar
              // on short phones. Keep the two witness dots visible as well.
              final compactEditor = widget.dimensionEditor &&
                  (_trace != null || _outlet != null || widget.fieldMeasurement != null ||
                      widget.printCheck.needsManualLocation) &&
                  !keyboard &&
                  !wide &&
                  !full &&
                  box.maxHeight >= (widget.projection != null ? 420 : 525) &&
                  box.maxHeight < 700;
              final photoHeight = widget.projection != null && box.maxHeight < 525
                  ? (box.maxHeight - 294).clamp(150, 210).round()
                  : (box.maxHeight - 420).clamp(210, 280).round();
              return Flex(
                  direction: wide ? Axis.horizontal : Axis.vertical,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (showPhoto)
                      Expanded(
                          flex: compactEditor ? photoHeight : (wide ? 6 : 4),
                          child: drawing()),
                    if (!full)
                      Expanded(
                          key: const ValueKey('scan-compare-fields'),
                          flex: compactEditor
                              ? box.maxHeight.round() - photoHeight
                              : (wide ? 5 : 6),
                          child: LayoutBuilder(
                              builder: (_, panel) => _fields(panel)))
                  ]);
            }))));
  }
}

// One ring only. A second dot would suggest a known end or length.
class _OutletOriginPainter extends CustomPainter {
  const _OutletOriginPainter(this.start, this.direction);
  final Offset start, direction;

  @override
  void paint(Canvas canvas, Size size) {
    final axis = direction - start;
    if (axis.distance == 0) return;
    final u = axis / axis.distance;
    final stroke = Paint()
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round;
    for (final halo in [true, false]) {
      stroke.color = halo ? Colors.white : const Color(0xff1558bb);
      stroke.strokeWidth = halo ? 5 : 3;
      canvas.drawCircle(start, 6, stroke);
      canvas.drawLine(start + u * 6, start + u * axis.distance.clamp(15.0, 40.0), stroke);
    }
  }

  @override
  bool shouldRepaint(_OutletOriginPainter old) =>
      old.start != start || old.direction != direction;
}

// The pipe and the print have separate colours. Keep the connecting
// leaders thin, and leave the original number visible through the overlay.
// Measured in unscaled canvas coordinates, capped at five display pixels.
double _labelPadding(double scale) => math.min(3.0, 5 / scale);

class _PipeSpanPainter extends CustomPainter {
  _PipeSpanPainter(this.a, this.b, this.pipe, this.label,
      {required this.transform, this.connect = true}) : super(repaint: transform);
  final TransformationController transform;
  final bool connect;
  final Offset a, b;
  final IsoDotLine pipe;
  final Rect label;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    final scale = transform.value.getMaxScaleOnAxis().clamp(1.0, 12.0);
    canvas.clipRect(label.inflate(_labelPadding(scale)), clipOp: ClipOp.difference);
    final stroke = Paint()..strokeCap = StrokeCap.round;
    for (final halo in [true, false]) {
      stroke.color = halo ? Colors.white : const Color(0xff1558bb);
      stroke.strokeWidth = (halo ? 2 : 1) / scale;
      // A projection is not parallel to the actual pipe. Never add
      // fictional extension strokes joining the two on the drawing.
      if (connect) {
        canvas.drawLine(a, pipe.a, stroke);
        canvas.drawLine(b, pipe.b, stroke);
      }
      stroke.strokeWidth = (halo ? 4.8 : 3.2) / scale;
      canvas.drawLine(pipe.a, pipe.b, stroke);
      for (final end in [pipe.a, pipe.b]) {
        canvas.drawCircle(end, (halo ? 3.5 : 2.5) / scale, stroke);
      }
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_PipeSpanPainter old) =>
      a != old.a || b != old.b || pipe != old.pipe || label != old.label || connect != old.connect;
}

class _DimensionLinePainter extends CustomPainter {
  _DimensionLinePainter(this.a, this.b, this.label, this.color, this.transform)
      : super(repaint: transform);
  final TransformationController transform;
  final Color color;
  final Offset a, b;
  final Rect label;
  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    final scale = transform.value.getMaxScaleOnAxis().clamp(1.0, 12.0);
    canvas.clipRect(label.inflate(_labelPadding(scale)), clipOp: ClipOp.difference);
    final stroke = Paint()
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round;
    for (final halo in [true, false]) {
      stroke.color = halo ? Colors.white : color;
      stroke.strokeWidth = (halo ? 3.4 : 1.6) / scale;
      canvas.drawLine(a, b, stroke);
      for (final p in [a, b]) {
        canvas.drawCircle(p, 3.8 / scale, stroke);
      }
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_DimensionLinePainter old) =>
      a != old.a || b != old.b || label != old.label || color != old.color;
}
