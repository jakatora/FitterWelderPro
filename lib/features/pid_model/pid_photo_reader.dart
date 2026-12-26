import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderAbstractViewport;
import '../../i18n/app_language.dart';
import '../../widgets/local_record_scope.dart';
import '../../widgets/account_session_popup.dart';
import '../../services/help_search.dart' show normalizeForSearch;
import 'pid_guide.dart';
import 'pid_practice.dart';
import 'pid_catalog.dart' show EvrbSlot;
import 'pid_info.dart';
import 'pid_pipe_flow_mark.dart';
import 'pid_project.dart';
import 'pid_work_log.dart';
import 'pid_work_export.dart';
import 'pid_reader.dart';
import 'pid_viewport.dart' show drawingRect;

part 'pid_photo_search.dart';
part 'pid_first_steps.dart';
part 'pid_sheet_arrows.dart';
part 'pid_work_ui.dart';
part 'pid_work_export_view.dart';

typedef PhotoMark = ({PidNote? note, PipeTrace? part});

/// Coordinates and tolerances are expressed in the original drawing space.
PhotoMark? markAt(
    Offset at, List<PidNote> notes, List<PipeTrace> parts, double tolerance) {
  return _marksAt(at, notes, parts, tolerance).singleOrNull;
}

bool _isLine(PipeTrace part) =>
    part.info.kind == PidKind.pipe || part.info.kind == PidKind.instrumentLine;

Rect _includeArrow(Rect area, PipeTrace? line) {
  final arrow = line?.info.flowMark;
  if (line == null || arrow == null || !arrow.visible) return area;
  return area.expandToInclude(arrow.sourceArea(
      Offset(line.x1, line.y1), Offset(line.x2, line.y2)));
}

Map<String, Set<Rect>> _labelPositions(List<PidNote> notes) {
  final positions = <String, Set<Rect>>{};
  for (final n in notes) {
    final tag = n.text.trim().toUpperCase();
    if (tag.isNotEmpty) (positions[tag] ??= {}).add(n.box);
  }
  return positions;
}

PipeTrace? _partForLabel(
    PidNote note, Iterable<PipeTrace> matches, Set<Rect> positions) {
  final nearby = matches.where((part) => part.info.evidence?.overlaps(note.box) == true);
  if (positions.length == 1) return nearby.singleOrNull ?? matches.singleOrNull;

  // A tag may be printed on several branches even if only one was traced.
  // Its evidence must identify one occurrence in both directions.
  final match = nearby.singleOrNull;
  final box = match?.info.evidence;
  return box != null && positions.where(box.overlaps).singleOrNull == note.box
      ? match
      : null;
}

List<PhotoMark> _marksAt(
    Offset at, List<PidNote> notes, List<PipeTrace> parts, double tolerance) {
  // The area of an OCR box is not a confidence score. Keep every distinct
  // printed mark under the pointer, and count a linked symbol only once.
  final labels = <(String, Rect)>{};
  final marks = <PhotoMark>[];
  final represented = <PipeTrace>{};
  for (final n in notes) {
    if (!n.box.contains(at)) continue;
    final tag = n.text.trim().toUpperCase();
    if (tag.isEmpty || !labels.add((tag, n.box))) continue;
    final matches = parts.where((p) =>
        p.info.source != PidSource.candidate &&
        p.info.tag.trim().toUpperCase() == tag);
    final linked = matches.isEmpty ? null : _partForLabel(n, matches, {
      for (final other in notes)
        if (other.text.trim().toUpperCase() == tag) other.box,
    });
    marks.add((note: n, part: linked));
    if (linked != null) represented.add(linked);
  }
  for (final p in parts) {
    if (!_isLine(p) && p.info.evidence?.contains(at) == true &&
        represented.add(p)) {
      marks.add((note: null, part: p));
    }
  }
  final nearby = <(PipeTrace, double)>[];
  for (final p in parts) {
    // When a label covers a junction, compare the actual line strokes
    // independently of the centre of any symbol under the same tap.
    if (marks.isNotEmpty && !_isLine(p)) continue;
    final a = Offset(p.x1, p.y1),
        v = Offset(p.x2 - p.x1, p.y2 - p.y1),
        delta = at - a;
    final t = v.distanceSquared == 0
        ? 0.0
        : ((delta.dx * v.dx + delta.dy * v.dy) / v.distanceSquared)
            .clamp(0.0, 1.0);
    final distance = (at - a - v * t).distance;
    if (distance < tolerance) nearby.add((p, distance));
  }
  if (nearby.isEmpty) return marks;
  final closest = nearby.reduce((a, b) => a.$2 <= b.$2 ? a : b);
  // A small fraction of the tap tolerance accounts for photo pixels and finger
  // placement. A distinct nearest line still opens with one tap.
  final limit = closest.$2 + tolerance * .25;
  final targets = {
    for (final (part, distance) in nearby)
      if (distance <= limit) part,
  };
  // Keep the one-tap text/symbol behaviour over an isolated line. At a
  // junction the bounding box alone must not hide competing pipe ends.
  if (marks.isNotEmpty && targets.length < 2) return marks;
  return [
    ...marks,
    for (final part in targets)
      if (!represented.contains(part)) (note: null, part: part),
  ];
}

// [source] is the unrotated coordinate space, including any letterboxing.
// RotatedBox transforms hit tests for us. Only overlays outside it, search
// and zoom targets need this forward mapping.
Offset _viewPoint(Offset p, Size source, int turns) => switch (turns % 4) {
  1 => Offset(source.height - p.dy, p.dx),
  2 => Offset(source.width - p.dx, source.height - p.dy),
  3 => Offset(p.dy, source.width - p.dx),
  _ => p,
};

Rect _viewRect(Rect rect, Size source, int turns) => Rect.fromPoints(
    _viewPoint(rect.topLeft, source, turns),
    _viewPoint(rect.bottomRight, source, turns));

class PidPhotoReader extends StatefulWidget {
  const PidPhotoReader(
      {super.key,
      required this.drawing,
      required this.notes,
      required this.parts,
      required this.onPart,
      this.onTrace,
      this.onVerifyPipe,
      this.onDirection,
      this.revealOnOpen = false,
      this.turns = 0,
      this.onTurnLeft,
      this.onReadLabels,
      this.readingLabels = false,
      this.labelHint,
      this.turnEnabled = true,
      this.work,
      required this.onNote,
      required this.onUnknown});
  final PidDrawing drawing;
  final List<PidNote> notes;
  final List<PipeTrace> parts;
  final ValueChanged<PipeTrace> onPart;
  final ValueChanged<PipeTrace>? onTrace;
  final ValueChanged<PipeTrace>? onDirection;
  final Future<PipeTrace?> Function(PipeTrace)? onVerifyPipe;
  final PidWorkLog? work;
  final bool revealOnOpen;
  final int turns;
  final VoidCallback? onTurnLeft;
  final VoidCallback? onReadLabels;
  final bool readingLabels;
  final String? labelHint;
  final bool turnEnabled;
  final ValueChanged<PidNote> onNote;
  final ValueChanged<Offset> onUnknown;
  @override
  State<PidPhotoReader> createState() => _PidPhotoReaderState();
}

class _PidPhotoReaderState extends State<PidPhotoReader> {
  final transform = TransformationController();
  final viewerKey = GlobalKey();
  final _toolbarKey = GlobalKey();
  final _pagerKey = GlobalKey();
  final _detailsKey = GlobalKey();
  PipeTrace? _verified;
  Size? _lastViewSize;
  List<GuideEntry> guide = [];
  late final Future<List<GuideEntry>> _guideLoad;
  PhotoMark? pinned, hover;
  // A line midpoint can be far off screen after zooming into a junction.
  // Keep the tap in original photo coordinates, independent of rotation.
  (Offset, Set<PipeTrace>)? _crossing;
  _PhotoSelection? selection;
  late List<_PhotoHit> _points;
  Offset? unknown;
  Map<String,PidWorkEntry>? workEntries;
  bool workError = false;
  int _loadId = 0;
  late _WorkTargets targets;
  Future<void> readWork() async {
    final log = widget.work;
    final id = ++_loadId;
    if(log == null) return;
    try {
      final entries = await log.read();
      if (mounted && id == _loadId && log.owner.isCurrent) {
        setState(() {
          workEntries = entries;
          workError = false;
        });
      }
    } catch (_) {
      if (mounted && id == _loadId && log.owner.isCurrent) {
        setState(() => workError = true);
      }
    }
  }

  Future<void> editWork(String anchor, String label) async {
    final log = widget.work;
    if (log == null || !log.owner.isCurrent || workEntries == null) return;
    final changed = await showOwnerBoundDialog<bool>(
      context:context,
      barrierDismissible: false,
      builder:(_) => _WorkEditor(log,anchor,label,workEntries![anchor]),
    );
    if (mounted && log.owner.isCurrent && changed == true) await readWork();
  }

  Future<void> showWork() async {
    final log = widget.work;
    final entries = workEntries;
    if (log == null || entries == null || !log.owner.isCurrent) return;
    final pl = context.language == AppLanguage.pl;
    final selected = await showOwnerBoundBottomSheet<PidWorkEntry>(
      context:context, isScrollControlled:true,
      builder:(ctx) => _WorkList(entries.values, targets, pl, (items) async {
        final source=targets;
        final result=await Navigator.of(ctx).push<_ExportResult>(
          ownerBoundPageRoute<_ExportResult>(fullscreenDialog:true,
            builder:(_)=>_WorkExportView(items,source,log,pl,
                ()=> mounted && identical(targets,source) &&
                  widget.work?.sheet==log.sheet && log.owner.isCurrent)));
        if (!mounted || !ctx.mounted || !log.owner.isCurrent || result==null) return;
        Navigator.pop(ctx);
        if(result == _ExportResult.refresh){
          await readWork();
        }else{
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content:Text(tr('Zapisano wykaz prac w CSV.', 'Work log saved as CSV.'))));
        }
      }),
    );
    if (!mounted || selected == null || !log.owner.isCurrent ||
        widget.work?.sheet != log.sheet) {
      return;
    }
    final mark = targets.lookup(selected.anchor);
    if (mark == null) {
      await editWork(selected.anchor, selected.label);
      return;
    }
    final region = _workRegion(mark);
    final area = _includeArrow(region, mark.part);
    if (area != region && area.longestSide <= region.longestSide * 6) {
      // A job is anchored at the label, but the flow arrow can be at
      // the opposite end of the pipe. Keep both in the same viewport.
      frameRegion(area,
          marginFactor:
              math.max(1.22, 2.5 * region.longestSide / area.longestSide));
    } else {
      frameRegion(region);
    }
    setState(() {
      _crossing = null;
      _verified = null;
      pinned=mark;
      selection=null;
      unknown=null;
      hover=null;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && pinned == mark) _revealDrawing();
    });
  }

  @override
  void initState() {
    super.initState();
    _points = _readingPoints(widget);
    targets = _WorkTargets(widget);
    readWork().then((_) {
      if (!mounted || !widget.revealOnOpen) return;
      // The work counter can add a row on narrow devices. Only scroll at
      // first open, after that row has been measured, and never interrupt
      // the fitter's own scroll or skip a direction warning.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !widget.revealOnOpen || selection != null || pinned != null) return;
        _revealDrawing(initial: true);
      });
    });
    _guideLoad = GuideEntry.load().onError((Object error, StackTrace stack) => <GuideEntry>[]);
    _guideLoad.then((items) {
      if (mounted) setState(() => guide = items);
    });
  }

  @override
  void didUpdateWidget(PidPhotoReader old) {
    super.didUpdateWidget(old);
    if (!identical(old.drawing, widget.drawing) || !identical(old.parts,widget.parts) || !identical(old.notes,widget.notes)) {
      if(identical(selection?.hits,_points)) selection=null;
      _points = _readingPoints(widget);
    }
    if (old.turns != widget.turns) {
      targets = _WorkTargets(widget);
      hover = null;
      final crossing = _crossing;
      final zoom = transform.value.getMaxScaleOnAxis();
      transform.value = Matrix4.identity();
      if (crossing != null && zoom > 1) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted || _crossing != crossing) return;
          _frameChoice(crossing.$1, pinned?.part, crossing.$2, zoom);
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && _crossing == crossing) _revealDrawing();
          });
        });
      }
    }
    if (old.work?.sheet != widget.work?.sheet ||
        !identical(old.work?.owner, widget.work?.owner)) {
      workEntries = null;
      workError = false;
      readWork();
    }
    if (!identical(old.drawing, widget.drawing) ||
        !identical(old.parts, widget.parts) ||
        !identical(old.notes, widget.notes)) {
      if (!identical(old.drawing.preview, widget.drawing.preview) ||
          old.drawing.width != widget.drawing.width || old.drawing.height != widget.drawing.height) {
        _lastViewSize = null;
        transform.value = Matrix4.identity();
      }
      // A type correction replaces a single trace, not its position on
      // the sheet. Keep focus only for this unambiguous in-place edit.
      final previous = pinned?.part;
      final index = previous == null ? -1 : old.parts.indexOf(previous);
      final samePart = pinned?.note == null && index >= 0 &&
          identical(old.drawing, widget.drawing) &&
          old.work?.sheet == widget.work?.sheet &&
          identical(old.work?.owner, widget.work?.owner) &&
          identical(old.notes, widget.notes) &&
          old.parts.length == widget.parts.length &&
          // Comparing arrows may change a neighbouring section. Keep the
          // originally selected pipe when it is still the identical object.
          (identical(previous, widget.parts[index]) ||
              old.parts.asMap().entries.every((e) =>
                  e.key == index || identical(e.value, widget.parts[e.key]))) &&
          previous!.x1 == widget.parts[index].x1 &&
          previous.y1 == widget.parts[index].y1 &&
          previous.x2 == widget.parts[index].x2 &&
          previous.y2 == widget.parts[index].y2;
      targets = _WorkTargets(widget);
      if (!samePart) _crossing = null;
      _verified = null;
      pinned = samePart ? (part: widget.parts[index], note: null) : null;
      selection = null;
      hover = null;
      unknown = null;
    }
  }

  @override
  void dispose() {
    transform.dispose();
    super.dispose();
  }

  String tr(String p, String e) => context.tr(pl: p, en: e);

  Future<void> searchSheet() async {
    final drawing = widget.drawing;
    final session = LocalRecordSession.capture();
    final notes = widget.notes;
    final parts = widget.parts;
    final entries = await _guideLoad;
    if (!mounted || !session.isCurrent ||
        !identical(widget.drawing, drawing) ||
        !identical(widget.parts, parts) ||
        !identical(widget.notes, notes)) {
      return;
    }
    final hits = _photoHits(drawing, notes, parts,
        context.language == AppLanguage.pl, entries);
    final result = await Navigator.of(context).push<_PhotoSelection>(
      MaterialPageRoute(builder: (_) => LocalRecordScope(
          originSession: session, restartOnAccountChange: false,
          builder: (context, session) => _PhotoSearch(
            hits, drawing, selection?.query ?? '', entries, turns: widget.turns,
          ))),
    );
    if (!mounted || !session.isCurrent || result == null ||
        !identical(widget.drawing, drawing) || !identical(widget.parts, parts) ||
        !identical(widget.notes, notes)) {
      return;
    }
    showResult(result);
  }

  bool _isRepeated(PidNote? label) {
    if (label == null) return false;
    final tag = label.text.trim().toUpperCase();
    return widget.notes.any((other) =>
        other.box != label.box && other.text.trim().toUpperCase() == tag);
  }

  void showResult(_PhotoSelection result) {
    final hit = result.hits[result.index];
    // Leave room to compare a repeated tag with the local branch. Include
    // a known arrow only if the printed label will still be legible.
    if (identical(result.hits,_points) && hit.mark.note != null) {
      // Keep the surrounding instrument circle, its number and nearby line visible.
      frameRegion(hit.region,marginFactor:6);
    } else if (!_isRepeated(hit.mark.note)) {
      frameRegion(hit.region);
    } else if (math.max(widget.drawing.width, widget.drawing.height) <=
        hit.region.longestSide * 7) {
      // The label is large enough to compare the branches side by side.
      transform.value = Matrix4.identity();
    } else {
      // Keep adjacent occurrences in a stable frame when paging. A distant
      // occurrence must never shrink this one to a dot on a large sheet.
      final tag = hit.mark.note!.text.trim().toUpperCase();
      Rect withArrow(_PhotoHit item) => _includeArrow(item.region, item.mark.part);

      final limit = hit.region.longestSide * 6;
      var area = withArrow(hit);
      for (final other in result.hits) {
        if (other.mark.note?.text.trim().toUpperCase() != tag) continue;
        area = area.expandToInclude(withArrow(other));
        if (area.longestSide > limit) {
          area = withArrow(hit);
          break;
        }
      }
      if (area.longestSide > limit) area = hit.region;
      final ratio = area.longestSide / hit.region.longestSide;
      frameRegion(area, marginFactor: math.max(1.22, 4.5 / ratio));
    }
    setState(() {
      selection = result;
      _crossing = null;
      _verified = null;
      pinned = hit.mark;
      hover = null;
      unknown = null;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && selection == result) _revealDrawing();
    });
  }

  // The pager, work counter and zoom controls can each add a line. Measure
  // after layout and align to a complete row, even with large system fonts.
  void _revealDrawing({bool initial = false, bool onlyIfVisible = false}) {
    final viewer = viewerKey.currentContext;
    if (viewer == null) return;
    final position = Scrollable.maybeOf(viewer)?.position;
    if (position == null || !position.hasContentDimensions ||
        !position.hasPixels || position.axisDirection != AxisDirection.down ||
        position.isScrollingNotifier.value ||
        (initial && position.pixels != position.minScrollExtent)) {
      return;
    }
    final box = viewer.findRenderObject() as RenderBox?;
    final toolbar = _toolbarKey.currentContext?.findRenderObject();
    if (box == null || !box.hasSize || toolbar == null) return;
    final viewport = RenderAbstractViewport.maybeOf(box);
    if (viewport == null) return;
    double top(RenderObject item) => viewport.getOffsetToReveal(item, 0).offset;
    final start = top(box);
    final end = start + box.size.height;
    final height = position.viewportDimension;
    if (onlyIfVisible &&
        (start >= position.pixels + height || end <= position.pixels)) {
      return;
    }

    final overflow = end - height;
    final actions = top(toolbar);
    final pager = _pagerKey.currentContext?.findRenderObject();
    // A small overrun on opening is preferable to hiding the sheet title.
    if (initial && overflow <= box.size.height * .2 &&
        MediaQuery.orientationOf(context) != Orientation.landscape) {
      return;
    }
    final target = overflow <= position.minScrollExtent
        ? position.minScrollExtent
        : initial || overflow <= actions
            ? actions
            : pager == null ? start : top(pager);
    final offset = target.clamp(position.minScrollExtent, position.maxScrollExtent);
    if ((offset - position.pixels).abs() > .5) position.jumpTo(offset.toDouble());
  }

  void frameRegion(Rect region, {double minimumZoom = 1, double marginFactor = 2.5}) {
    final viewSize = viewerKey.currentContext?.size;
    if (viewSize == null || viewSize.isEmpty) return;
    final source = widget.turns.isOdd ? viewSize.flipped : viewSize;
    final page = drawingRect(source, widget.drawing);
    final scale = page.width / widget.drawing.width;
    final centre = _viewPoint(page.topLeft + region.center * scale, source, widget.turns);
    final span = widget.turns.isOdd ? region.size.flipped : region.size;
    final zoom = math.min(
      viewSize.width / math.max(1, span.width * scale * marginFactor),
      viewSize.height / math.max(1, span.height * scale * marginFactor),
    ).clamp(minimumZoom, math.max(7.0, minimumZoom)).toDouble();
    _centerView(viewSize, centre, zoom);
  }

  // The transform is in logical pixels, while the sheet is fitted inside the
  // viewer. Map the point under its centre back through the fitted rectangle
  // before changing size. This preserves manual pans as well as search hits.
  void _resizeView(Size size) {
    final old = _lastViewSize;
    if (size.isEmpty || old == size) return;
    _lastViewSize = size;
    final matrix = transform.value;
    final zoom = matrix.getMaxScaleOnAxis();
    if (old == null || zoom <= 1) return;
    final drawing = widget.drawing;
    Rect page(Size view) {
      final source = widget.turns.isOdd ? view.flipped : view;
      return _viewRect(drawingRect(source, drawing), source, widget.turns);
    }
    final before = page(old);
    final after = page(size);
    if (before.isEmpty || after.isEmpty) return;
    final centre = transform.toScene(old.center(Offset.zero));
    final target = after.topLeft +
        (centre - before.topLeft) * (after.width / before.width);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted &&
          _lastViewSize == size &&
          identical(matrix, transform.value) &&
          identical(drawing, widget.drawing)) {
        _centerView(size, target, zoom);
        if (selection != null || pinned != null) {
          _revealDrawing(onlyIfVisible: true);
        }
      }
    });
  }

  void _centerView(Size viewSize, Offset centre, double zoom) {
    final x = (viewSize.width / 2 - centre.dx * zoom)
        .clamp(viewSize.width * (1 - zoom), 0.0);
    final y = (viewSize.height / 2 - centre.dy * zoom)
        .clamp(viewSize.height * (1 - zoom), 0.0);
    transform.value = Matrix4.identity()
      ..translateByDouble(x, y, 0, 1)
      ..scaleByDouble(zoom, zoom, 1, 1);
  }

  void _frameChoice(Offset point, PipeTrace? part, Set<PipeTrace>? lines, double currentZoom) {
    final drawing = widget.drawing;
    final area = Rect.fromCenter(center: point,
        width: drawing.width * .16, height: drawing.height * .16);
    final evidence = part?.info.evidence;
    if (part != null && !_isLine(part) && evidence != null &&
        !evidence.isEmpty && evidence.contains(point)) {
      // A tap near one end of an assembly should still show both connections.
      frameRegion(evidence, marginFactor: 1.22);
    } else if (lines != null && part?.info.flowMark?.visible == true) {
      // Keep the crossing in view. Only shift the centre towards a
      // confirmed arrow when both fit at the user's current zoom.
      final both = _includeArrow(area, part);
      final view = viewerKey.currentContext?.size;
      final source = widget.turns.isOdd ? view?.flipped : view;
      final zoom = math.max(2.5, currentZoom);
      final scale = source == null ? 0.0 :
          drawingRect(source, drawing).width / drawing.width * zoom;
      bool fits(Rect region) => source != null &&
          region.width * scale <= source.width &&
          region.height * scale <= source.height;
      if (fits(both)) {
        // The stored location may describe only the tip. Leave context
        // around it, including nearby arrows on the other candidate lines
        // when they fit. Never change which pipe owns an arrow.
        final padding = math.min(drawing.width, drawing.height) * .045;
        Rect include(Rect region, PipeTrace line) {
          final arrow = line.info.flowMark;
          if (arrow == null || !arrow.visible) return region;
          final box = arrow.sourceArea(Offset(line.x1, line.y1),
              Offset(line.x2, line.y2)).inflate(padding);
          return region.expandToInclude(box);
        }
        final primary = include(both, part!);
        final neighbours = lines.fold(primary, include);
        final frame = neighbours.longestSide <= both.longestSide * 1.5 &&
                fits(neighbours)
            ? neighbours
            : fits(primary) ? primary : both;
        frameRegion(frame, minimumZoom: zoom, marginFactor: 1.22);
      } else {
        frameRegion(area, minimumZoom: zoom);
      }
    } else {
      frameRegion(area, minimumZoom: math.max(2.5, currentZoom));
    }
  }

  Future<void> _verify(PipeTrace part) async {
    // A cancelled second review must not inherit the previous success.
    if (_verified != null) setState(() => _verified = null);
    final session = LocalRecordSession.capture();
    final saved = await widget.onVerifyPipe?.call(part);
    if (!mounted || !session.isCurrent || saved == null) return;
    // The form can close before the parent has rebuilt with the new trace.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !session.isCurrent || !identical(pinned?.part, saved)) return;
      setState(() {
        _verified = saved;
        hover = null;
      });
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !session.isCurrent || !identical(pinned?.part, saved)) return;
        final details = _detailsKey.currentContext;
        if (details != null) Scrollable.ensureVisible(details);
      });
    });
  }

  Future<void> selectAt(Offset point, double tolerance) async {
    (Offset, Set<PipeTrace>)? crossing;
    final drawing = widget.drawing;
    final parts = widget.parts;
    final notes = widget.notes;
    final marks = _marksAt(point, notes, parts, tolerance);
    PhotoMark? selected = marks.singleOrNull;
    if (marks.length > 1) {
      final pl = context.language == AppLanguage.pl;
      final session = LocalRecordSession.capture();
      final lines = {
        for (final mark in marks)
          if (mark.part case final p? when _isLine(p)) p,
      };
      final linesOnly = marks.every((m) => m.note == null && lines.contains(m.part));
      final hasSymbol = marks.any((m) => m.part != null && !_isLine(m.part!));
      // A printed mark can also be a symbol misread as letters. Show the
      // original pixels once and keep both choices available independently.
      final mixed = marks.any((m) => m.part != null) &&
          marks.any((m) => m.part == null && m.note != null);
      final choices = [
        ...marks.where((m) => m.part != null && !lines.contains(m.part)),
        ...marks.where((m) => m.part == null),
        ...marks.where((m) => lines.contains(m.part)),
      ];
      final chosen = await showOwnerBoundBottomSheet<PhotoMark>(
        context: context,
        isScrollControlled: true,
        builder: (ctx) => SafeArea(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(ctx).height *
                (MediaQuery.orientationOf(ctx) == Orientation.landscape ? .94 : .75)),
            child: ScrollConfiguration(
              behavior: ScrollConfiguration.of(ctx).copyWith(scrollbars: false),
              child: Scrollbar(
                thumbVisibility: true,
                child: ListView(
                  primary: true,
                  shrinkWrap: true,
                  padding: EdgeInsets.zero,
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
                      child: Text(linesOnly
                          ? MediaQuery.orientationOf(ctx) == Orientation.landscape
                              ? ctx.tr(pl: 'Wybierz linię (${choices.length})', en: 'Choose a line (${choices.length})')
                              : ctx.tr(pl: 'Którą linię chcesz sprawdzić?', en: 'Which line do you want to inspect?')
                          : lines.isNotEmpty
                              ? ctx.tr(pl: 'Wybierz element (${choices.length})', en: 'Choose an item (${choices.length})')
                              : ctx.tr(pl: 'Który element chcesz sprawdzić?', en: 'Which item do you want to inspect?'),
                          style: Theme.of(ctx).textTheme.titleLarge),
                    ),
                    if (mixed && hasSymbol)
                      _OverlapSource(drawing: drawing,
                          marks: marks.where((m) => !lines.contains(m.part)).toList(),
                          point: point, turns: widget.turns),
                    for (final mark in choices)
                      _MarkChoice(mark: mark, polish: pl, guide: guide, turns: widget.turns,
                          crossing: lines.contains(mark.part) ? (drawing, point) : null),
                    TextButton(
                      onPressed: () => Navigator.pop(ctx),
                      child: Text(ctx.tr(pl: 'Anuluj', en: 'Cancel')),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      if (!mounted || !session.isCurrent || chosen == null ||
          !identical(widget.drawing, drawing) ||
          !identical(widget.parts, parts) || !identical(widget.notes, notes)) {
        return;
      }
      if (chosen.note == null && lines.contains(chosen.part)) {
        crossing = (point, lines);
      }
      _frameChoice(point, chosen.part, crossing?.$2,
          transform.value.getMaxScaleOnAxis());
      selected = chosen;
    }
    setState(() {
      selection = null;
      _verified = null;
      _crossing = crossing;
      pinned = selected;
      hover = null;
      unknown = selected == null ? point : null;
    });
    if (marks.length > 1) {
      // The fit button may wrap to a second row and push the arrow below
      // the screen. Reveal the measured viewer after the toolbar settles.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && pinned == selected) _revealDrawing();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final d = widget.drawing, pl = context.language == AppLanguage.pl;
    final mark = hover ?? pinned,
        n = mark?.note,
        p = mark?.part,
        info = p?.info;
    final workKey = mark == null || widget.work == null ? null : targets.keyOf(mark);
    final work = workEntries?[workKey];
    final raw = n?.text ?? info?.original ?? '';
    final repeated = _isRepeated(n);
    final code = info?.instrumentCode;
    final entry = guideForPart(info, guide) ?? guideForMark(code ?? raw, guide);
    final possibleValve = _possibleValve(info);
    final title = n?.text ??
        (possibleValve
            ? _possibleValveTitle(info!, pl)
            : code != null
            ? [if (!info!.tag.toUpperCase().startsWith(code)) code, info.tag]
                .where((s) => s.isNotEmpty)
                .join(' ')
            : p != null && _isLine(p) && info!.kind == PidKind.pipe
                ? tr('Rurociąg', 'Pipe')
                : info == null
                    ? null
                    : [
                        info.noun(pl),
                        if (info.tag.isNotEmpty) info.tag,
                        if (_searchableDn(info).isNotEmpty) 'DN ${_searchableDn(info)}',
                      ].join(' '));
    final showGuideTitle = entry != null &&
        title != entry.title(pl) &&
        title?.startsWith('${entry.title(pl)} ') != true;
    final text = entry == null
        ? n?.caption(pl) ?? info?.instrumentMeaning(pl)
        : entry.body(pl);
    final flow = info?.flowMark;
    final focused = mark != null || unknown != null;
    final results = selection;
    final lesson = results != null && identical(results.hits,_points) && mark==pinned && hover==null ? results : null;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      LayoutBuilder(builder: (context, constraints) {
        // Keep the search controls and the selected bubble on the same
        // landscape phone screen. The source image remains BoxFit.contain.
        final available = MediaQuery.sizeOf(context).height -
            MediaQuery.viewPaddingOf(context).vertical -
            kToolbarHeight -
            70;
        final size = Size(constraints.maxWidth,
            (constraints.maxWidth * .75).clamp(160.0, available.clamp(160.0, 580.0)));
        _resizeView(size);
        final sourceSize = widget.turns.isOdd ? size.flipped : size;
        final rect = drawingRect(sourceSize, d), scale = rect.width / d.width;
        Offset? locate(Offset pos) =>
            rect.contains(pos) ? (pos - rect.topLeft) / scale : null;
        double tapTolerance() =>
            math.min(10, 6 / (scale * transform.value.getMaxScaleOnAxis()));
        PhotoMark? hit(Offset pos) {
          final point = locate(pos);
          return point == null
              ? null
              : markAt(
                  point,
                  widget.notes,
                  widget.parts,
                  tapTolerance());
        }

        // The text bubble lives outside the rotated/zoomed photo. Keep
        // confirmed flow arrows clear when framing either a pipe or its tag.
        final arrowAreas = [
          if (focused)
            for (final pipe in widget.parts)
              if (pipe.info.flowMark case final flow? when flow.visible)
                _viewRect(
                  flow
                      .sourceArea(Offset(pipe.x1, pipe.y1), Offset(pipe.x2, pipe.y2))
                      .scaleOnSheet(rect.topLeft, scale),
                  sourceSize,
                  widget.turns,
                ),
        ];
        final labelAreas = [
          if (arrowAreas.isNotEmpty || p != null)
            for (final note in widget.notes)
              _viewRect(note.box.scaleOnSheet(rect.topLeft, scale),
                  sourceSize, widget.turns),
        ];
        // Reserve the actual strokes of identically tagged pipes. A
        // diagonal's bounding rectangle would hide most of the sheet.
        Offset project(double x, double y) => _viewPoint(
            rect.topLeft + Offset(x, y) * scale, sourceSize, widget.turns);
        final tag = p?.info.tag.trim().toUpperCase() ?? '';
        final crossing = mark == pinned ? _crossing : null;
        final sameTag = [
          if (crossing != null)
            for (final pipe in crossing.$2)
              (project(pipe.x1, pipe.y1), project(pipe.x2, pipe.y2))
          else if (tag.isNotEmpty && p != null && _isLine(p))
            for (final pipe in widget.parts)
              if (_isLine(pipe) && pipe.info.tag.trim().toUpperCase() == tag)
                (project(pipe.x1, pipe.y1), project(pipe.x2, pipe.y2)),
        ];
        final highlight = n?.box ??
            info?.evidence ??
            (p == null
                ? null
                : Rect.fromPoints(Offset(p.x1, p.y1), Offset(p.x2, p.y2))
                    .inflate(2));
        final compactActions = widget.onTurnLeft != null &&
            constraints.maxWidth < 14 * MediaQuery.textScalerOf(context).scale(14) + 82;
        return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Wrap(key: _toolbarKey, spacing: 8, children: [
            if (widget.notes.any((n) => n.text.trim().isNotEmpty) ||
                widget.parts.any((p) => _searchablePart(p.info)))
              TextButton.icon(
                key: const ValueKey('pid-photo-search'),
                onPressed: searchSheet,
                icon: const Icon(Icons.search),
                label: Text(compactActions ? tr('Szukaj', 'Search') : tr('Szukaj na rysunku', 'Search drawing')),
              ),
            if (widget.onReadLabels != null)
              TextButton.icon(
                key: const ValueKey('pid-read-labels'),
                style: TextButton.styleFrom(disabledForegroundColor: Theme.of(context).colorScheme.onSurface),
                onPressed: widget.readingLabels ? null : widget.onReadLabels,
                icon: widget.readingLabels
                    ? const SizedBox.square(dimension: 18, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.document_scanner_outlined),
                label: Text(widget.readingLabels ? tr('Odczyt…', 'Reading…') : tr('Odczytaj napisy', 'Read labels')),
              ),
            if (widget.onTurnLeft != null)
              IconButton(
                key: const ValueKey('pid-turn-photo'),
                tooltip: tr('Obróć widok w lewo', 'Rotate view left'),
                onPressed: widget.turnEnabled ? widget.onTurnLeft : null,
                icon: const Icon(Icons.rotate_90_degrees_ccw_outlined),
              ),
            if (workError)
              TextButton.icon(onPressed:readWork, icon:const Icon(Icons.refresh),
                  label:Text(tr('Ponów odczyt notatek','Retry loading notes')))
            else if (workEntries != null && workEntries!.isNotEmpty)
              TextButton.icon(key:const ValueKey('pid-work-list'), onPressed:showWork,
                  icon:const Icon(Icons.checklist),
                  label:Text('${tr('Moje prace','My work')} · ${workEntries!.values.where((e)=>e.state == PidWorkState.done).length}/${workEntries!.length}')),
            ListenableBuilder(listenable: transform, builder: (context, _) {
              if (transform.value.getMaxScaleOnAxis() < 1.01) return const SizedBox.shrink();
              if (compactActions) {
                return IconButton(
                    tooltip: tr('Cały arkusz', 'Fit sheet'),
                    onPressed: () => transform.value = Matrix4.identity(),
                    icon: const Icon(Icons.fit_screen_outlined));
              }
              return TextButton.icon(
                onPressed: () => transform.value = Matrix4.identity(),
                icon: const Icon(Icons.fit_screen_outlined),
                label: Text(tr('Cały arkusz', 'Fit sheet')),
              );
            }),
          ]),
          if (widget.labelHint case final hint? when !focused && selection == null)
            Padding(padding: const EdgeInsets.only(bottom: 8), child: Semantics(
                liveRegion: true, child: Text(hint, style: Theme.of(context).textTheme.bodyMedium))),
          if (results != null && results.query.trim().isNotEmpty && results.hits.length > 1)
            KeyedSubtree(
              key: _pagerKey,
              child: _PhotoPager(results,
                  onShow: showResult,
                  onClose: () => setState(() => selection = null)),
            ),
          SizedBox.fromSize(
            key: viewerKey,
            size: size,
            child: ClipRRect(
                borderRadius: BorderRadius.circular(12),
                child: Stack(fit: StackFit.expand, children: [
                  InteractiveViewer(
                      transformationController: transform,
                      maxScale: 12,
                      child: RotatedBox(
                        key: const ValueKey('pid-photo-orientation'),
                        quarterTurns: widget.turns,
                        child: MouseRegion(
                          cursor: SystemMouseCursors.precise,
                          onHover: (event) {
                            final next = hit(event.localPosition);
                            if (next != hover) setState(() => hover = next);
                          },
                          onExit: (_) {
                            if (hover != null) setState(() => hover = null);
                          },
                          child: GestureDetector(
                              behavior: HitTestBehavior.opaque,
                              onTapUp: (event) {
                                final point = locate(event.localPosition);
                                if (point == null) return;
                                selectAt(point, tapTolerance());
                              },
                              child: Stack(fit: StackFit.expand, children: [
                                Image.memory(d.displayImage,
                                    fit: BoxFit.contain,
                                    semanticLabel: tr(
                                        'Oryginalny schemat instalacji',
                                        'Original process drawing')),
                                if (p != null && n == null && _isLine(p))
                                  Positioned.fill(child: IgnorePointer(
                                    child: ListenableBuilder(listenable: transform, builder: (context, _) {
                                      return CustomPaint(painter: _SelectedLine(
                                        rect.topLeft + Offset(p.x1, p.y1) * scale,
                                        rect.topLeft + Offset(p.x2, p.y2) * scale,
                                        transform.value.getMaxScaleOnAxis(),
                                      ));
                                    }),
                                  ))
                                else if (highlight != null)
                                  ListenableBuilder(listenable: transform, builder: (context, child) {
                                    final zoom = transform.value.getMaxScaleOnAxis();
                                    final box = Rect.fromLTWH(
                                        rect.left + highlight.left * scale,
                                        rect.top + highlight.top * scale,
                                        math.max(3 / zoom, highlight.width * scale),
                                        math.max(3 / zoom, highlight.height * scale));
                                    return Positioned.fromRect(rect: box.inflate(2 / zoom),
                                        child: IgnorePointer(child: DecoratedBox(
                                          decoration: BoxDecoration(
                                            border: Border.all(color: Colors.deepOrange, width: 2 / zoom),
                                            borderRadius: BorderRadius.circular(3 / zoom),
                                          ),
                                        )));
                                  }),
                              ]))))),
                  // Without label locations, leave the original text at
                  // crossings visible and put the details in the card only.
                  if (focused && !(repeated && results != null) &&
                      !(sameTag.length > 1 && labelAreas.isEmpty))
                    ListenableBuilder(
                        listenable: transform,
                        builder: (context, _) {
                          final point = crossing?.$1 ?? highlight?.center ?? unknown;
                          if (point == null) return const SizedBox.shrink();
                          final screen = MatrixUtils.transformPoint(
                              transform.value, _viewPoint(rect.topLeft + point * scale, sourceSize, widget.turns));
                          if (!(Offset.zero & size).contains(screen)) {
                            return const SizedBox.shrink();
                          }
                          final summary = entry?.title(pl) ??
                              text?.split(RegExp(r'(?<=[.!?])\s+')).first ??
                              title ??
                              tr('Sprawdź znak w legendzie',
                                  'Check the project legend');
                          final diameter = p != null && _isLine(p) && n == null
                              ? _searchableDn(p.info)
                              : '';
                          // Leave nearby nozzle numbers clear on a short sheet.
                          // The full definition is also in the card below.
                          final compactTag = results != null && n != null &&
                              entry != null && title != null &&
                              title.isNotEmpty && compactActions;
                          final route = crossing != null && info != null && !info.routeConflict
                              ? info.routeLabel(pl).trim() : '';
                          final sourceHint = switch (flow?.source) {
                            PidFlowSource.drawing => '',
                            PidFlowSource.user => tr('Kierunek od użytkownika', 'User-set direction'),
                            _ => tr('Sprawdź kierunek', 'Check direction'),
                          };
                          final line = route.isNotEmpty
                              ? [
                                  [route, if (diameter.isNotEmpty) 'DN $diameter'].join(' · '),
                                  if (info?.kind == PidKind.pipe && sourceHint.isNotEmpty)
                                    sourceHint,
                                ].join('\n')
                              : diameter.isNotEmpty
                              ? '$title · DN $diameter'
                              : compactTag ? title
                              : title == null || title == summary
                              ? summary
                              : entry != null && (!showGuideTitle ||
                                  (info != null && n == null && info.tag.isNotEmpty &&
                                   title.startsWith(info.noun(pl))))
                                  ? title
                                  : '$title · $summary';
                          return IgnorePointer(
                              child: CustomSingleChildLayout(
                                  delegate: _LabelPlacement(screen,
                                      p != null && _isLine(p) && tag.isEmpty &&
                                          flow?.visible != true && results == null,
                                      MatrixUtils.transformRect(transform.value,
                                          _viewRect(rect, sourceSize, widget.turns)), [
                                    for (final arrow in arrowAreas)
                                      MatrixUtils.transformRect(transform.value, arrow).inflate(8),
                                  ], [
                                    for (final area in labelAreas)
                                      MatrixUtils.transformRect(transform.value, area),
                                  ], [
                                    if (sameTag.length > 1)
                                      for (final (a, b) in sameTag)
                                        (MatrixUtils.transformPoint(transform.value, a),
                                         MatrixUtils.transformPoint(transform.value, b)),
                                  ]),
                                  child: Padding(
                                      padding: const EdgeInsets.all(6),
                                      child: DecoratedBox(
                                          decoration: BoxDecoration(
                                              color: const Color(0xf2143831),
                                              borderRadius:
                                                  BorderRadius.circular(9)),
                                          child: Padding(
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                      horizontal: 10,
                                                      vertical: 6),
                                              child: Text(line,
                                                  maxLines: 2,
                                                  overflow:
                                                      TextOverflow.ellipsis,
                                                  textAlign: TextAlign.center,
                                                  style: const TextStyle(
                                                      color: Colors.white,
                                                      fontSize: 14,
                                                      fontWeight: FontWeight
                                                          .w500)))))));
                        }),
                ]))),
        ]);
      }),
      if (!focused)
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Text(
              widget.parts.isEmpty && widget.notes.isEmpty
                  ? tr(
                      'Nie rozpoznano oznaczeń. Zrób jaśniejsze zdjęcie z bliska lub dotknij symbolu, by sprawdzić go ręcznie.',
                      'No markings detected. Take a brighter close-up or tap a symbol to check it manually.')
                  : tr(
                      'Dotknij oznaczenia lub wskaż je kursorem.',
                      'Tap a mark or point to it with the cursor.'),
              style: Theme.of(context).textTheme.bodyMedium),
        ),
      if(!focused)
        Wrap(spacing:6, children:[
          if(_points.isNotEmpty)
            FilledButton.tonalIcon(key:const Key('pid-first-step'),
              onPressed:()=>showResult((hits:_points,index:0,query:'')),
              icon:const Icon(Icons.my_location_outlined),
              label:Text(tr('Od czego zacząć?', 'Where do I start?'))),
          const PidPracticeButton(),
        ]),
      if (focused)
        Card(
            key: _detailsKey,
            child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (p != null && identical(_verified, p))
                        Wrap(
                          spacing: 10,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            Semantics(
                              liveRegion: true,
                              child: Text(tr('Zapisano dane rury', 'Pipe details saved'),
                                  style: Theme.of(context).textTheme.titleMedium),
                            ),
                            TextButton.icon(
                              key: const Key('pid-back-to-crossing'),
                              onPressed: () => _revealDrawing(),
                              icon: const Icon(Icons.center_focus_strong_outlined),
                              label: Text(tr('Pokaż na rysunku', 'Show on drawing')),
                            ),
                          ],
                        )
                      else
                        Text(
                          title ??
                              tr('Nieodczytane oznaczenie',
                                  'Unidentified mark'),
                          style: Theme.of(context).textTheme.titleMedium),
                      if (showGuideTitle) Text(entry.title(pl)),
                      if (lesson == null && hover == null && n?.text.trim().toUpperCase() == 'P' && info==null)
                        Text(tr('Samo P nie wystarcza. Przy aparaturze może dotyczyć ciśnienia, a przy pompie być częścią jej numeru. Sprawdź pełny opis i legendę.',
                          'P alone is ambiguous. It may refer to pressure on an instrument or form part of a pump tag. Check the full label and legend.')),
                      if(lesson!=null && mark!=null) ...[
                        const SizedBox(height:6),
                        Semantics(liveRegion:true,child: Text(_readHint(mark,pl,widget.turns),key:const Key('pid-reading-hint'))),
                        if (_points.length > 1) ...[
                          const SizedBox(height: 8),
                          Row(children: [
                            if (lesson.index > 0)
                              IconButton.filledTonal(
                                key: const Key('pid-prev-point'),
                                tooltip: tr('Poprzedni przykład', 'Previous example'),
                                icon: const Icon(Icons.chevron_left),
                                onPressed: () => showResult((hits: _points, index: lesson.index-1, query: '')),
                              )
                            else
                              const SizedBox(width: 48),
                            Expanded(child: Semantics(liveRegion: true, child: Text(
                              tr('Przykład ${lesson.index+1} z ${_points.length}', 'Example ${lesson.index+1} of ${_points.length}'),
                              textAlign: TextAlign.center, style: Theme.of(context).textTheme.titleSmall))),
                            if (lesson.index+1 < _points.length)
                              IconButton.filledTonal(
                                key: const Key('pid-next-point'),
                                tooltip: tr('Następny przykład', 'Next example'),
                                icon: const Icon(Icons.chevron_right),
                                onPressed: () => showResult((hits: _points, index: lesson.index+1, query: '')),
                              )
                            else
                              const SizedBox(width: 48),
                          ]),
                          Text(tr('Kolejność przykładów nie potwierdza połączenia.',
                              'Example order does not prove a connection.'),
                              style: Theme.of(context).textTheme.bodySmall),
                        ],
                        TextButton(key:const Key('pid-end-points'),
                          onPressed:(){
                            transform.value=Matrix4.identity();
                            setState((){selection=null;pinned=null;hover=null;});
                          }, child:Text(tr('Zakończ','Finish'))),
                      ],
                      if (info?.kind == PidKind.evrb && info!.evrbTags.isNotEmpty)
                        Text(_evrbLabel(info, pl, hover == null ? selection?.query ?? '' : '')),
                      if (entry?.source == 'legend' && entry?.image != null)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 8),
                          child: Wrap(
                            crossAxisAlignment: WrapCrossAlignment.center,
                            spacing: 10,
                            runSpacing: 4,
                            children: [
                              Image.asset(
                                'assets/pid/guide/${entry!.image}',
                                width: 82,
                                height: 48,
                                fit: BoxFit.contain,
                                semanticLabel: entry.title(pl),
                              ),
                              Text(
                                tr('Przykład z legendy R&I', 'R&I legend example'),
                                style: Theme.of(context).textTheme.bodySmall,
                              ),
                            ],
                          ),
                        ),
                      if (p != null && !_isLine(p) && n == null &&
                          p.info.tag.isEmpty && p.info.route.isNotEmpty &&
                          !p.info.routeConflict && code == null)
                        Text('${tr('Linia', 'Line')} · ${p.info.routeLabel(pl)}'),
                      if (text != null && text != title)
                        Text(text)
                      else if (!repeated && (n != null || unknown != null))
                        Text(tr(
                            'Sprawdź znak w legendzie projektu lub wyszukaj go w słowniku.',
                            'Check the project legend or search the dictionary.')),
                      if (repeated && p == null)
                        Text(tr(
                            'To oznaczenie się powtarza. Wskaż linię lub symbol obok napisu, żeby sprawdzić dane.',
                            'This label appears more than once. Select the nearby line or symbol to check its details.'),
                            key: const ValueKey('pid-repeated-label')),
                      if (p != null && _isLine(p)) ...[
                        if (p.info.route.isNotEmpty && !p.info.routeConflict)
                          Text('${tr('Linia', 'Line')} · ${p.info.routeLabel(pl)}'),
                        if (p.info.dn.isNotEmpty && p.info.dnOrigin != 'conflict')
                          Text('DN ${p.info.dn}'),
                        if (p.info.pipeFluidCode.isNotEmpty)
                          Text('${tr('Kod medium', 'Fluid code')} · ${p.info.pipeFluidCode} (${p.info.fluidSource(pl)})'),
                        if (flow?.source == PidFlowSource.unreadable)
                          Text(tr('Strzałka nieczytelna. Kierunek nieustalony.', 'Unreadable arrow. Direction unknown.'))
                        else if (p.info.kind == PidKind.pipe && flow?.visible != true && widget.onDirection == null)
                          Text(tr('Kierunek przepływu do sprawdzenia na schemacie.',
                              'Check the flow direction on the drawing.')),
                      ],
                      if (info != null && info.legendCaption.isNotEmpty)
                        Text('${tr("Legenda", "Legend")} · ${info.legendCaption}',
                            key: const Key('pid-reader-legend'),
                            style: Theme.of(context).textTheme.titleSmall),
                      if (possibleValve && lesson == null && mark != null)
                        Text(_readHint(mark,pl,widget.turns),key:const Key('pid-valve-check'))
                      else if (!possibleValve && info?.needsReview == true)
                        Text(info!.legendCaption.isNotEmpty
                            ? tr('Typ z legendy. Sprawdź DN, oznaczenie i połączenia.',
                                'Type from legend. Check the DN, tag and connections.')
                            : tr('Rozpoznanie wymaga potwierdzenia na schemacie.',
                                'Check this identification against the drawing.')),
                      if (p != null && flow != null && flow.visible)
                        Text(
                            [
                              tr('Kierunek na arkuszu', 'Direction on sheet'),
                              flow.direction(Offset(p.x1, p.y1), Offset(p.x2, p.y2), pl, turns: widget.turns),
                              if (flow.source == PidFlowSource.user) tr('wpis użytkownika', 'user entry'),
                            ].join(' · ')),
                      if (p != null && p.info.kind == PidKind.pipe &&
                          p.length > 0 && widget.onDirection != null)
                        OutlinedButton.icon(
                          key: const ValueKey('pid-reader-direction'),
                          icon: const Icon(Icons.compare_arrows),
                          label: Text(flow?.visible == true
                              ? tr('Zmień kierunek', 'Edit direction')
                              : tr('Sprawdź kierunek', 'Check direction')),
                          onPressed: () => widget.onDirection!(p),
                        ),
                      if (p != null && widget.onTrace != null &&
                          p.info.kind == PidKind.pipe && p.length > 0)
                        FilledButton.tonalIcon(
                          key: const ValueKey('pid-reader-trace'),
                          icon: const Icon(Icons.route_outlined),
                          label: Text(tr('Pokaż przebieg rury', 'Trace pipe')),
                          onPressed: () => widget.onTrace!(p),
                        ),
                      if (p != null && p.info.canVerifyPipe && p.length > 0 &&
                          widget.onVerifyPipe != null)
                        OutlinedButton.icon(
                          key: const ValueKey('pid-reader-verify'),
                          icon: const Icon(Icons.fact_check_outlined),
                          label: Text(tr('Sprawdź dane rury', 'Check pipe details')),
                          onPressed: () => _verify(p),
                        ),
                      if (mark != null && workKey != null && workEntries != null && !workError)
                        _WorkButton(work, () => editWork(workKey, _workTitle(mark, pl))),
                      Wrap(spacing: 8, children: [
                        if (mark != null)
                          TextButton(
                              onPressed: () => n != null
                                  ? widget.onNote(n)
                                  : widget.onPart(p!),
                              child: Text(tr('Szczegóły', 'Details'))),
                        if (unknown != null && mark == null)
                          TextButton(
                              onPressed: () => widget.onUnknown(unknown!),
                              child: Text(
                                  tr('Oznacz na rysunku', 'Mark on drawing'))),
                        TextButton(
                            onPressed: () => Navigator.push(
                                context,
                                MaterialPageRoute<void>(
                                    builder: (_) => PidGuidePage(
                                        initialQuery: entry?.original ?? ''))),
                            child: Text(
                                tr('Słownik oznaczeń', 'Symbol dictionary')))
                      ])
                    ]))),
    ]);
  }
}


class _OverlapSource extends StatelessWidget {
  const _OverlapSource({required this.drawing, required this.marks, required this.point, required this.turns});
  final int turns;
  final PidDrawing drawing;
  final List<PhotoMark> marks;
  final Offset point;

  @override
  Widget build(BuildContext context) {
    final width = drawing.width.toDouble(), height = drawing.height.toDouble();
    if (width <= 0 || height <= 0) return const SizedBox.shrink();
    final page = Rect.fromLTWH(0, 0, width, height);
    var region = Rect.fromCenter(center: point, width: width * .18, height: height * .08);
    for (final mark in marks) {
      final box = _workRegion(mark);
      if (box.isFinite && box.contains(point)) region = region.expandToInclude(box);
    }
    region = region.intersect(page);
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: AspectRatio(
            aspectRatio: 3.2,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(10),
              child: RotatedBox(quarterTurns: turns, child: LayoutBuilder(builder: (context, bounds) {
                final w = bounds.maxWidth, h = bounds.maxHeight;
                final scale = math.min(w / region.width, h / region.height) * .83;
                // Keep the frame on the sheet at a page edge. Use only the
                // viewer's rotation, never the OCR label's reading angle.
                double offset(double size, double extent, double centre) =>
                    extent <= size ? (size - extent) / 2 :
                        (size / 2 - centre * scale).clamp(size - extent, 0.0).toDouble();
                return Stack(key: const ValueKey('pid-overlap-source'), children: [
                  Positioned(
                    left: offset(w, width * scale, region.center.dx),
                    top: offset(h, height * scale, region.center.dy),
                    width: width * scale,
                    height: height * scale,
                    child: Image.memory(drawing.displayImage,
                        fit: BoxFit.fill,
                        semanticLabel: context.tr(pl: 'Zbliżenie z rysunku', en: 'Drawing close-up'),
                        errorBuilder: (_, __, ___) => const SizedBox.shrink()),
                  ),
                ]);
              })),
            ),
          ),
        ),
      ),
    );
  }
}

/// A common crop at the touch point, with only this stroke highlighted.
/// No inferred connections or arrowheads are added to the source image.
class _BranchPreview extends StatelessWidget {
  const _BranchPreview(this.drawing, this.point, this.pipe, this.turns);
  final PidDrawing drawing;
  final Offset point;
  final PipeTrace pipe;
  final int turns;

  @override
  Widget build(BuildContext context) {
    final w = drawing.width.toDouble(), h = drawing.height.toDouble();
    if (w <= 0 || h <= 0) return const Icon(Icons.timeline);
    return SizedBox(
      width: 68, height: 54,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(8),
        child: RotatedBox(quarterTurns: turns, child: LayoutBuilder(
          builder: (_, bounds) {
            final scale = math.max(bounds.maxWidth / w, bounds.maxHeight / h) * 4;
            final origin = Offset(
              (bounds.maxWidth / 2 - point.dx * scale).clamp(bounds.maxWidth - w * scale, 0.0),
              (bounds.maxHeight / 2 - point.dy * scale).clamp(bounds.maxHeight - h * scale, 0.0),
            );
            return Stack(fit: StackFit.expand, children: [
              Positioned(
                left: origin.dx, top: origin.dy, width: w * scale, height: h * scale,
                child: Image.memory(drawing.displayImage, fit: BoxFit.fill,
                    excludeFromSemantics: true,
                    errorBuilder: (_, __, ___) => const SizedBox.shrink()),
              ),
              CustomPaint(painter: _SelectedLine(
                origin + Offset(pipe.x1, pipe.y1) * scale,
                origin + Offset(pipe.x2, pipe.y2) * scale, 1)),
            ]);
          },
        )),
      ),
    );
  }
}

class _MarkChoice extends StatelessWidget {
  const _MarkChoice({required this.mark, required this.polish,
      required this.guide, required this.turns, this.crossing});
  final (PidDrawing, Offset)? crossing;

  // Location on this view, never inferred flow. At a junction two pieces
  // on opposite sides can have exactly the same arrow, tag, DN and fluid.
  String? _side(PipeTrace pipe) {
    final hit = crossing?.$2;
    if (hit == null) return null;
    final a = Offset(pipe.x1, pipe.y1) - hit;
    final b = Offset(pipe.x2, pipe.y2) - hit;
    final (near, far) =
        a.distanceSquared <= b.distanceSquared ? (a, b) : (b, a);
    if (far.distance == 0 || near.distance > math.min(10, far.distance * .12)) {
      return null;
    }
    final v = _viewPoint(far - near, Size.zero, turns);
    if (v.dx.abs() > v.dy.abs() * 2.4) {
      return v.dx > 0
          ? (polish ? 'Odcinek po prawej' : 'Segment on the right')
          : (polish ? 'Odcinek po lewej' : 'Segment on the left');
    }
    if (v.dy.abs() > v.dx.abs() * 2.4) {
      return v.dy > 0
          ? (polish ? 'Odcinek poniżej' : 'Segment below')
          : (polish ? 'Odcinek powyżej' : 'Segment above');
    }
    return null;
  }
  final int turns;
  final PhotoMark mark;
  final bool polish;
  final List<GuideEntry> guide;

  @override
  Widget build(BuildContext context) {
    final part = mark.part;
    final note = mark.note;
    final info = part?.info;
    final code = info?.instrumentCode;
    final line = part != null && _isLine(part);
    final route = info == null || info.routeConflict
        ? '' : info.routeLabel(polish).trim();
    final tag = info?.tag.trim() ?? '';
    final title = note?.text.trim() ??
        (line && route.isNotEmpty ? route : [
          if (code != null && !tag.toUpperCase().startsWith(code)) code,
          if (tag.isNotEmpty) tag,
        ].join(' '));
    final description = guideForPart(info, guide)?.title(polish) ??
        guideForMark(code ?? note?.text ?? '', guide)?.title(polish) ??
        info?.noun(polish) ??
        note?.caption(polish)?.split(RegExp(r'(?<=[.!?])\s+')).first ??
        (note != null && !note.pdfText
            ? (polish ? 'Sprawdź odczyt tekstu' : 'Check text against drawing')
            : (polish ? 'Napis na rysunku' : 'Printed label'));
    var icon = note != null ? Icons.text_fields : Icons.category_outlined;
    String? orientation;
    if (line) {
      final delta = Size((part.x2 - part.x1).abs(), (part.y2 - part.y1).abs());
      final Size(width: dx, height: dy) = turns.isOdd ? delta.flipped : delta;
      final horizontal = dx > dy * 2.4, vertical = dy > dx * 2.4;
      icon = horizontal ? Icons.horizontal_rule
          : vertical ? Icons.more_vert : Icons.show_chart;
      orientation = horizontal ? (polish ? 'Pozioma' : 'Horizontal')
          : vertical ? (polish ? 'Pionowa' : 'Vertical')
          : (polish ? 'Ukośna' : 'Diagonal');
    }
    final arrow = part?.info.flowMark;
    final direction = line && arrow != null && arrow.visible
        ? arrow.direction(Offset(part.x1, part.y1), Offset(part.x2, part.y2),
            polish, turns: turns)
        : '';
    final side = line ? _side(part) : null;
    final details = [
      if (side != null) side
      else if (orientation != null && direction.isEmpty) orientation
      else if (orientation == null && title.isNotEmpty && title != description) description,
      if (direction.isNotEmpty)
        (polish ? 'Strzałka $direction' : 'Arrow $direction')
      else if (line && info?.kind == PidKind.pipe)
        polish ? 'Sprawdź kierunek' : 'Check direction',
      if (direction.isNotEmpty && arrow?.source == PidFlowSource.user)
        polish ? 'wpis użytkownika' : 'user entry',
      if (info != null && _searchableDn(info).isNotEmpty) 'DN\u00a0${_searchableDn(info)}',
      if (info != null && info.pipeFluidCode.isNotEmpty)
        '${polish ? 'Medium' : 'Fluid'}\u00a0${info.pipeFluidCode}',
      if (route.isNotEmpty && title != route) route,
      if (info?.needsReview == true) polish ? 'do sprawdzenia' : 'needs review',
    ];
    return ListTile(
      leading: crossing != null && line
          ? _BranchPreview(crossing!.$1, crossing!.$2, part, turns)
          : Icon(icon),
      title: Text(title.isEmpty ? description : title),
      subtitle: details.isEmpty ? null : Text(details.join(' · ')),
      onTap: () => Navigator.pop(context, mark),
    );
  }
}

extension on Rect {
  Rect scaleOnSheet(Offset origin, double scale) =>
      Rect.fromPoints(origin + topLeft * scale, origin + bottomRight * scale);
}

class _LabelPlacement extends SingleChildLayoutDelegate {
  const _LabelPlacement(this.anchor, this.duplicatePipeLabel, this.photo, this.arrows, this.labels, this.pipes);
  final bool duplicatePipeLabel;
  final Rect photo;
  final List<(Offset, Offset)> pipes;

  bool coversPipe(Rect rect) {
    for (final (a, b) in pipes) {
      // Separating axes are the two screen axes and the segment normal.
      if (!rect.overlaps(Rect.fromPoints(a, b).inflate(2))) continue;
      final v = b - a, centre = rect.center - a;
      final distance = (v.dx * centre.dy - v.dy * centre.dx).abs();
      final extent = v.dx.abs() * (rect.height / 2 + 2) +
          v.dy.abs() * (rect.width / 2 + 2);
      if (distance <= extent) return true;
    }
    return false;
  }

  final List<Rect> labels;
  final Offset anchor;
  final List<Rect> arrows;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) =>
      constraints.loosen();

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    final x = size.width - childSize.width;
    final y = size.height - childSize.height;
    final below = anchor.dy < size.height / 2;
    final ys = below ? [y, 0.0] : [0.0, y];
    final focus = Rect.fromCircle(center: anchor, radius: 8);
    // Keep the existing centered position if possible. In dense areas
    // prefer the edge covering the least arrow evidence.
    var best = Offset(x / 2, ys.first);
    var score = double.infinity;
    var textScore = double.infinity;
    var inkScore = double.infinity;
    double overlap(Rect bounds, List<Rect> areas) {
      var total = 0.0;
      for (final area in areas) {
        if (!bounds.overlaps(area)) continue;
        final hit = bounds.intersect(area);
        total += hit.width * hit.height;
      }
      return total;
    }
    // On manifolds there may be arrows across both edges of the sheet.
    // Try the space just inside those rows before obscuring any direction.
    for (final inset in [0.0, if (arrows.isNotEmpty) y * 0.25]) {
      for (final dx in [x / 2, 0.0, x]) {
        for (final edge in ys) {
          final offset = Offset(dx, edge == 0 ? inset : edge - inset);
          final bounds = offset & childSize;
          if (bounds.overlaps(focus) || coversPipe(bounds)) continue;
          final covered = overlap(bounds, arrows);
          if (covered > score) continue;
          final text = overlap(bounds, labels);
          // A portrait photo on a tablet often has a wide blank margin.
          // Preserve even unrecognised print when a margin is available.
          final ink = overlap(bounds, [photo]);
          if (covered == 0 && text == 0 && ink == 0) return offset;
          if (covered < score || text < textScore ||
              (text == textScore && ink < inkScore)) {
            inkScore = ink;
            best = offset;
            score = covered;
            textScore = text;
          }
        }
      }
    }
    // On a very crowded diagram the details card already provides the
    // same information. Clip the duplicate badge outside the viewport
    // instead of hiding a direction or tag. Keep the viewport size stable.
    // OCR may have found only one cell of a schedule. On small devices
    // large text can cover another cell even at the best free edge.
    // The full pipe description stays in the card below the photograph.
    if (duplicatePipeLabel) {
      final badge = (best & childSize).deflate(6);
      final visible = photo.intersect(Offset.zero & size);
      if (!visible.isEmpty &&
          overlap(badge, [visible]) > visible.width * visible.height * .09) {
        return Offset(0, size.height);
      }
    }
    if (arrows.length > 1 || pipes.isNotEmpty || labels.isNotEmpty) {
      final badge = (best & childSize).deflate(5);
      if (badge.overlaps(focus) || coversPipe(badge) ||
          arrows.any(badge.overlaps) ||
          labels.any(badge.overlaps)) {
        return Offset(0, size.height);
      }
    }
    return best;
  }

  @override
  bool shouldRelayout(_LabelPlacement oldDelegate) =>
      duplicatePipeLabel != oldDelegate.duplicatePipeLabel ||
      anchor != oldDelegate.anchor ||
      photo != oldDelegate.photo ||
      arrows != oldDelegate.arrows ||
      labels != oldDelegate.labels ||
      pipes != oldDelegate.pipes;
}

class _SelectedLine extends CustomPainter {
  const _SelectedLine(this.a, this.b, this.zoom);
  final Offset a, b;
  final double zoom;

  @override
  void paint(Canvas canvas, Size size) {
    // A translucent stroke keeps the arrow and printed line style visible.
    canvas.drawLine(a, b, Paint()
      ..color = Colors.deepOrange.withValues(alpha: .42)
      ..strokeWidth = (6 + (zoom - 1).clamp(0, 6) * 1.6) / zoom
      ..strokeCap = StrokeCap.round);
    if (zoom >= 2.5) {
      // Keep dark, thick pipe strokes distinguishable at close range.
      canvas.drawLine(a, b, Paint()
        ..color = const Color(0xcaffb33f)
        ..strokeWidth = 3 / zoom
        ..strokeCap = StrokeCap.round);
    }
  }

  @override
  bool shouldRepaint(_SelectedLine old) => a != old.a || b != old.b || zoom != old.zoom;
}
