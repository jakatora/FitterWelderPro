import '../../widgets/workshop_app_bar.dart';
import '../../widgets/account_session_popup.dart';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import '../../i18n/app_language.dart';
import 'pid_junction_lesson.dart';
import 'pid_connection_view.dart' show PidConnectionMap, PidPathModel;
import 'pid_info.dart';
import 'pid_location.dart';
import '../../database/local_record_owner.dart';
import 'pid_line_sheets.dart';
import 'pid_walk_legend.dart';
import 'pid_arrow_review.dart';
import 'pid_mesh.dart';
import 'pid_photo_path.dart';
import 'pid_pipe_flow_mark.dart';
import 'pid_reader.dart';

part 'pid_path_walk.dart';

/// Shared only by successive snapshots of one open pipe path.
class PidArrowCursor {
  PipeTrace? next, walk;
  bool keptUnknown = false;
}

class PidPhotoPathView extends StatefulWidget {
  const PidPhotoPathView({super.key,required this.initial,required this.drawing,required this.parts,
    required this.industry,required this.radius,required this.bores,required this.turns, this.allowModel = true, this.saveArrow, this.cursor, this.reviewDirection, this.sourceSheet});
  final ({String id, LocalRecordOwner owner})? sourceSheet;
  final Future<bool?> Function(PipeTrace)? reviewDirection;
  final PidArrowCursor? cursor;
  final Future<bool> Function(PipeTrace, PidPipeFlowMark)? saveArrow;
  final bool allowModel;
  final PipeTrace initial;
  final PidDrawing drawing;
  final List<PipeTrace> parts;
  final PidIndustry industry;
  final double radius;
  final PidBoreScale bores;
  final int turns;
  @override
  State<PidPhotoPathView> createState()=>_PidPhotoPathViewState();
}

class _PidPhotoPathViewState extends State<PidPhotoPathView> {
  late final path=PidPhotoPath.trace(widget.initial,widget.parts);
  late final pins=[for(final e in path.ends)
    e.component ?? PipeTrace(e.position.dx,e.position.dy,e.position.dx,e.position.dy,TraceInk.symbol,
        PidInfo(kind:PidKind.drawingMark,evidence:Rect.fromCircle(center:e.position,radius:2)))];
  late final owners = <PipeTrace>{
    for(final end in path.ends)
      if(end.component case final port? when port.info.kind==PidKind.nozzle && !port.info.needsReview && port.info.to.isNotEmpty)
        ..._owner(port),
  };
  Iterable<PipeTrace> _owner(PipeTrace port) {
    final found=widget.parts.where((p)=>p.info.tag==port.info.to && !p.info.needsReview &&
        industrialFamilies.containsKey(p.info.kind) && p.info.evidence!=null).toList();
    return found.length==1?found:const [];
  }
  late final frame = PidPhotoPath.bounds([...path.strokes,...pins,...owners],Size(widget.drawing.width.toDouble(),widget.drawing.height.toDouble()));
  late final mesh=PipeMesh({...path.strokes,...path.ends.map((e)=>e.component).nonNulls,...owners}.toList(),
      industry:widget.industry,referenceRadius:widget.radius,boreScale:widget.bores);
  late final ordered = path.sectionsInOrder;
  late final unclear = ordered
      .where((p) => p.info.flowMark?.source == PidFlowSource.unreadable)
      .toList();
  late final manual = ordered
      .where((p) => p.info.flowMark?.source == PidFlowSource.user)
      .toList();
  bool reviewingManual = false;
  List<PipeTrace> get points => reviewingManual ? manual : unclear;
  int? reviewing;
  bool? previousUnknown;
  bool model = false;

  @override
  void initState() {
    super.initState();
    final lastStep = widget.cursor?.walk;
    widget.cursor?.walk = null;
    if (lastStep != null && !path.ends.any((e) => e.reason == PidPathBreak.arrows)) {
      final index = ordered.indexOf(lastStep);
      if (index >= 0) walking = index;
    }
    final pending = widget.cursor?.next;
    widget.cursor?.next = null;
    // The correction might split the path. Do not follow a mark across a
    // newly detected conflict or jump to an unrelated section by index.
    if (pending == null ||
        path.ends.any((e) => e.reason == PidPathBreak.arrows)) {
      return;
    }
    final index = unclear.indexOf(pending);
    if (index >= 0) {
      reviewing = index;
      previousUnknown = widget.cursor?.keptUnknown;
    }
  }

  int? walking;
  bool checking = false, failed = false;

  Future<void> checkDirection(PipeTrace pipe) async {
    if (checking) return;
    final review = widget.reviewDirection;
    if (review == null) return;
    setState(() {
      checking = true;
      failed = false;
    });
    bool? result;
    try {
      result = await review(pipe);
    } catch (_) {
      result = false;
    }
    if (!mounted) return;
    setState(() {
      checking = false;
      failed = result == false;
    });
  }

  bool originalOnly = false;
  void walkTo(int index) => setState(() {
    walking = index;
    failed = false;
    originalOnly = false;
  });
  final _stopActions = GlobalKey();
  int? selected;
  String tr(String pl,String en)=>context.tr(pl:pl,en:en);
  bool get pl=>context.language==AppLanguage.pl;
  String endName(PidPhotoEnd e) {
    final part=e.component;
    if (part == null) {
      return e.junction ? tr('Połączenie do sprawdzenia','Junction to verify') :
          tr('Koniec odczytanego odcinka','End of traced pipe');
    }
    final info=part.info;
    if(info.kind==PidKind.nozzle)return '${info.noun(pl)} ${[info.to,info.tag].where((s)=>s.isNotEmpty).join(' / ')}';
    return [
      info.noun(pl),
      if (info.tag.isNotEmpty) info.tag
      else if (!info.routeConflict && info.route.isNotEmpty) info.routeLabel(pl),
    ].join(' ');
  }
  String breakDescription(PidPathBreak reason) => switch (reason) {
    PidPathBreak.crossing => tr('Nie wiadomo, które odcinki są połączone', 'Unclear which sections connect'),
    PidPathBreak.arrows => tr('Sprzeczne kierunki przepływu', 'Conflicting flow directions'),
    PidPathBreak.fluid => tr('Różne kody medium', 'Different fluid codes'),
    PidPathBreak.diameter => tr('Zmiana DN bez potwierdzonej redukcji', 'DN changes without a confirmed reducer'),
    PidPathBreak.route => tr('Inny numer linii', 'Different line number'),
    PidPathBreak.missing => tr('Brakuje danych na jednym z odcinków', 'Line data missing on one section'),
    PidPathBreak.conflict => tr('Sprzeczne oznaczenia', 'Conflicting labels'),
    PidPathBreak.review => tr('Niepotwierdzony odcinek', 'Unverified section'),
    PidPathBreak.colour => tr('Zmiana koloru bez potwierdzenia linii', 'Colour changes without line confirmation'),
  };

  String neighbourLabel(PidPhotoEnd end, PipeTrace section, {bool current = false}) {
    final info = section.info;
    final a = Offset(section.x1, section.y1), b = Offset(section.x2, section.y2);
    // Location relative to this junction in the visible frame, never flow.
    var delta = (a - end.position).distance < (b - end.position).distance
        ? b - a : a - b;
    for (var i = 0; i < widget.turns % 4; i++) {
      delta = Offset(-delta.dy, delta.dx);
    }
    final horizontal = delta.dx < 0 ? tr('z lewej', 'left') : tr('z prawej', 'right');
    final vertical = delta.dy < 0 ? tr('u góry', 'above') : tr('na dole', 'below');
    final where = delta.dx.abs() > delta.dy.abs() * 2.4 ? horizontal :
      delta.dy.abs() > delta.dx.abs() * 2.4 ? vertical : '$vertical $horizontal';
    return [
      current ? tr('Wybrany','Selected') : where,
      if (info.routeConflict || info.dnOrigin == 'conflict')
        breakDescription(PidPathBreak.conflict)
      else ...[
        if (info.route.isNotEmpty && !info.localRoute &&
            !RegExp(r'^L-\d+$').hasMatch(info.route)) info.route,
        if (info.dn.isNotEmpty) 'DN ${info.dn}',
        if (info.pipeFluidCode.isNotEmpty) '${tr('medium','fluid')} ${info.pipeFluidCode}',
        if (info.needsReview) tr('do sprawdzenia', 'unverified'),
      ],
    ].join(' · ');
  }

  final _comparison = GlobalKey();

  void selectEnd(int index) {
    final fromWalk = walking != null;
    setState(() {
      walking = null;
      selected = index;
    });
    if (model || (!fromWalk && path.ends[index].nearby.isEmpty)) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || selected != index) return;
      final target = _comparison.currentContext ?? _stopActions.currentContext;
      if (target != null) {
        Scrollable.ensureVisible(target, alignment: .5,
            duration: const Duration(milliseconds: 220), curve: Curves.easeOut);
      }
    });
  }

  String _letter(int index) => index == 0 ? 'A' : 'B';

  Offset _arrowDelta(PipeTrace section) {
    var delta = Offset(section.x2 - section.x1, section.y2 - section.y1);
    for (var n = 0; n < widget.turns % 4; n++) {
      delta = Offset(-delta.dy, delta.dx);
    }
    return delta;
  }

  String _arrowTitle(PipeTrace section, int index) {
    final direction = section.info.flowMark!.direction(Offset.zero, _arrowDelta(section), pl);
    return '${_letter(index)} · $direction';
  }

  Rect _arrowBox(PipeTrace section) {
    final mark = section.info.flowMark!;
    final a = Offset(section.x1, section.y1);
    final b = Offset(section.x2, section.y2);
    final box = mark.reviewBox(a, b);
    final sheet = Rect.fromLTWH(0, 0,
        widget.drawing.width.toDouble(), widget.drawing.height.toDouble());
    return box.overlaps(sheet) ? box.intersect(sheet) : box;
  }

  void _zoomArrow(PipeTrace section, int index) {
    final active = reviewing;
    final cursor = widget.cursor;
    final save = widget.saveArrow;
    showOwnerBoundDialog<void>(
      context: context,
      builder: (_) => PidPartLocation(
        drawing: widget.drawing,
        region: _arrowBox(section).inflate(5),
        turns: widget.turns,
        title: active != null
            ? _pointTitle(active)
            : index < 0
                ? tr('Kierunek', 'Direction')
                : widget.saveArrow == null
                    ? _arrowTitle(section, index)
                    : tr('Strzałka ${_letter(index)}',
                        'Arrow ${_letter(index)}'),
        zoomOnOpen: true,
        area: true,
        minVisibleSpan: 72,
        footer: save == null
            ? null
            : PidArrowReview(
                original: section.info.flowMark!,
                atEdge: section.info.flowMark!.touchesEdge(
                    Offset(section.x1, section.y1), Offset(section.x2, section.y2),
                    widget.drawing.width, widget.drawing.height),
                delta: _arrowDelta(section),
                save: (mark) async {
                  final saved = await save(section, mark);
                  if (saved &&
                      active != null &&
                      !reviewingManual &&
                      unclear.length > 1) {
                    cursor?.next = unclear[(active + 1) % unclear.length];
                    cursor?.keptUnknown =
                        mark.source == PidFlowSource.unreadable;
                  }
                  return saved;
                },
              ),
      ),
    );
  }

  String _pointTitle(int index) => tr('Punkt ${index + 1} z ${points.length}',
      'Point ${index + 1} of ${points.length}');

  Widget _pointMap(int index) {
    final section = points[index];
    final pin = _arrowPin(_arrowBox(section));
    return PidConnectionMap(
      key: ObjectKey(section),
      drawing: widget.drawing,
      turns: widget.turns,
      current: pin,
      parts: [pin],
      strokes: path.strokes,
      arrows: const [],
      emphasized: [section],
      frame: frame,
      badge: (_) => '${index + 1}',
      name: (_) => _pointTitle(index),
      go: (_) => _zoomArrow(section, -1),
    );
  }

  Widget _pointActions(int index) {
    final section = points[index];
    final info = section.info;
    final details = [
      if (!info.routeConflict &&
          !info.localRoute &&
          info.route.isNotEmpty &&
          !RegExp(r'^L-\d+$').hasMatch(info.route))
        info.route,
      if (info.dn.isNotEmpty && info.dnOrigin != 'conflict') 'DN ${info.dn}',
      if (info.pipeFluidCode.isNotEmpty)
        '${tr('Medium', 'Fluid')} ${info.pipeFluidCode}',
    ];
    final style = Theme.of(context).textTheme;
    void move(int target) => setState(() {
          previousUnknown = null;
          reviewing = target;
        });
    final hint = reviewingManual
        ? "${tr('Wpis użytkownika', 'User entry')} · ${info.flowMark!.direction(Offset.zero, _arrowDelta(section), pl)}"
        : switch (previousUnknown) {
            true => tr('Poprzedni punkt nadal nieczytelny. Sprawdź kolejny.',
                'Previous point still unreadable. Check the next one.'),
            false => tr('Zapisano poprzedni kierunek. Sprawdź kolejny punkt.',
                'Previous direction saved. Check the next point.'),
            null => tr(
                'Kierunek nieustalony. Numer wskazuje miejsce na trasie.',
                'Direction unknown. The number marks the location on the pipe.'),
          };
    return SingleChildScrollView(
      key: const ValueKey('photo-path-point-panel'),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          IconButton(
            key: const Key('photo-path-prev'),
            tooltip: tr('Poprzedni punkt', 'Previous point'),
            icon: const Icon(Icons.chevron_left),
            onPressed: index == 0 ? null : () => move(index - 1),
          ),
          Expanded(
              child: Text(_pointTitle(index),
                  textAlign: TextAlign.center, style: style.titleMedium)),
          IconButton(
            key: const Key('photo-path-next'),
            tooltip: tr('Następny punkt', 'Next point'),
            icon: const Icon(Icons.chevron_right),
            onPressed:
                index + 1 == points.length ? null : () => move(index + 1),
          ),
        ]),
        if (details.isNotEmpty)
          Text(details.join(' · '),
              textAlign: TextAlign.center, style: style.bodyMedium),
        const SizedBox(height: 10),
        FilledButton.icon(
          key: ValueKey(reviewingManual
              ? 'photo-path-manual-$index'
              : 'photo-path-unreadable-$index'),
          onPressed: () => _zoomArrow(section, -1),
          icon: const Icon(Icons.zoom_in),
          label: Text(tr('Sprawdź na zdjęciu', 'Check on photo')),
        ),
        const SizedBox(height: 6),
        Semantics(
            liveRegion: true,
            child: Text(hint,
                textAlign: TextAlign.center, style: style.bodyMedium)),
        TextButton.icon(
          key: const Key('photo-path-end-review'),
          onPressed: () => setState(() => reviewing = null),
          icon: const Icon(Icons.route_outlined),
          label: Text(tr('Wróć do trasy', 'Back to path')),
        ),
      ]),
    );
  }

  Widget arrowButton(PipeTrace section, int number) {
    final mark = section.info.flowMark!;
    final source = mark.source == PidFlowSource.user
        ? tr('Wpis użytkownika', 'User entry')
        : tr('Odczyt z rysunku', 'From drawing');
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: OutlinedButton(
        key: ValueKey('photo-path-arrow-$number'),
        style: OutlinedButton.styleFrom(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        ),
        onPressed: () => _zoomArrow(section, number - 1),
        child: Row(children: [
          Transform.rotate(
            angle: mark.axis(Offset.zero, _arrowDelta(section)).direction,
            child: const Icon(Icons.arrow_forward_rounded),
          ),
          const SizedBox(width: 8),
          Expanded(child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(_arrowTitle(section, number - 1), style: const TextStyle(fontWeight: FontWeight.w700)),
              Text(source, style: Theme.of(context).textTheme.bodySmall),
            ],
          )),
          const Icon(Icons.zoom_in, size: 20),
        ]),
      ),
    );
  }

  Widget _arrowMap(PidPhotoEnd end, PipeTrace current) {
    // Frame both observations even when one lies beyond the stopped path.
    // Only the verified side gets a highlight. A and B open the same two
    // locations as the controls in the comparison below the map.
    final points = [
      for (final section in end.disputed)
        _arrowPin(_arrowBox(section)),
    ];
    final area = PidPhotoPath.bounds(
        [...path.strokes, ...points],
        Size(widget.drawing.width.toDouble(), widget.drawing.height.toDouble()));
    return PidConnectionMap(
      // A zoom on the original pipe would crop one or both arrows.
      key: ValueKey((end.last, end.position)),
      drawing: widget.drawing, turns: widget.turns, current: current,
      parts: points, strokes: path.strokes, arrows: const [],
      emphasized: path.to(end), frame: area,
      badge: _letter,
      name: (p) {
        final index = points.indexOf(p);
        return _arrowTitle(end.disputed[index], index);
      },
      go: (p) {
        final index = points.indexOf(p);
        _zoomArrow(end.disputed[index], index);
      },
    );
  }

  PipeTrace _arrowPin(Rect box) => PipeTrace(
      box.center.dx, box.center.dy, box.center.dx, box.center.dy,
      TraceInk.symbol, PidInfo(kind: PidKind.drawingMark, evidence: box));

  Widget compare(PidPhotoEnd end) {
    final theme = Theme.of(context);
    return Container(
      key: const ValueKey('photo-path-compare'),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(color:theme.colorScheme.surfaceContainerHigh,
          borderRadius:BorderRadius.circular(14)),
      child: Column(crossAxisAlignment:CrossAxisAlignment.stretch, children:[
        if (end.disputed.isNotEmpty) ...[
          Text(tr('Porównaj kierunki', 'Compare directions'), style:theme.textTheme.titleMedium),
          const SizedBox(height: 4),
          Text(tr('Sprawdź A i B na zdjęciu. Kierunek między nimi jest niepewny.',
              'Check A and B on the photo. Flow between them is uncertain.')),
          for (final (i, section) in end.disputed.indexed)
            arrowButton(section, i + 1),
          TextButton.icon(
            key: const ValueKey('photo-path-back-ends'),
            onPressed: () => setState(() => selected = null),
            icon: const Icon(Icons.route_outlined),
            label: Text(tr('Pokaż końce rury', 'Show pipe ends')),
          ),
        ] else ...[
        Text(tr('Porównaj odcinki','Compare sections'), style:theme.textTheme.titleMedium),
        const SizedBox(height:4),
        Text(neighbourLabel(end,end.last, current:true),
            style:theme.textTheme.bodyMedium?.copyWith(fontWeight:FontWeight.w700)),
        for (final section in end.nearby)
          Padding(padding:const EdgeInsets.only(top:6), child:Text(neighbourLabel(end, section))),
        const SizedBox(height:8),
        Text(tr('Położenie na zdjęciu. Połączenie niepotwierdzone.',
            'Position on photo. Connection unconfirmed.'),style:theme.textTheme.bodySmall),
        const SizedBox(height:6),
        FilledButton.tonalIcon(key:const ValueKey('photo-path-inspect'),
          onPressed:()=>showOwnerBoundDialog<void>(context:context,builder:(_)=>PidPartLocation(
            drawing:widget.drawing,region:Rect.fromCircle(center:end.position,radius:5),
            title:tr('Punkt na arkuszu','Point on sheet'),zoomOnOpen:true,area:true,
            turns:widget.turns,minVisibleSpan:72)),
          icon:const Icon(Icons.zoom_in), label:Text(tr('Powiększ punkt','Zoom to point'))),
        ],
      ]),
    );
  }

  String describe(PipeTrace p){
    final i=pins.indexOf(p);
    return i>=0?endName(path.ends[i]):p.info.label(pl);
  }
  void pick(PipeTrace p){
    final i=pins.indexOf(p);
    if(i>=0)selectEnd(i);
  }

  String? arrowAt(PidPhotoEnd end) {
    final t=end.last, mark=t.info.flowMark;
    if(mark==null || !mark.visible)return null;
    final a=Offset(t.x1,t.y1),b=Offset(t.x2,t.y2);
    final first=(end.position-a).distance<(end.position-b).distance;
    return mark.forward!=first ? tr('Strzałka w stronę tego punktu','Arrow toward this point') :
        tr('Strzałka od tego punktu','Arrow away from this point');
  }

  @override
  Widget build(BuildContext context) {
    final i=selected,end=i==null?null:path.ends[i],current=i==null?widget.initial:pins[i];
    final conflictIndex = path.ends.indexWhere((e) => e.reason == PidPathBreak.arrows);
    final conflict = conflictIndex >= 0;
    final marks=path.strokes.where((p)=>p.info.flowMark?.visible==true).length;
    final active = reviewing;
    final step = walking;
    final overview = active == null && step == null;
    void back() => setState(() {
      walking = null;
      reviewing = null;
    });
    final info = widget.initial.info;
    final verified = path.strokes.every((p) => !p.info.needsReview &&
        p.info.route.isNotEmpty && !p.info.localRoute &&
        !RegExp(r'^L-\d+$').hasMatch(p.info.route));
    final title = [
      info.noun(pl),
      if (!info.routeConflict)
        info.tag.isNotEmpty ? info.tag : info.routeLabel(pl),
      if (info.dn.isNotEmpty && info.dnOrigin != 'conflict') 'DN ${info.dn}',
    ].where((s) => s.isNotEmpty).join(' ');
    final map = step != null ? _walkMap(step) : active != null ? _pointMap(active) : model?PidPathModel(startInPerspective:true,mesh:mesh,pins:pins,current:current,frame:frame,turns:widget.turns,pl:pl,select:pick):
        end != null && end.disputed.isNotEmpty ? _arrowMap(end, current) :
        PidConnectionMap(drawing:widget.drawing,turns:widget.turns,current:current,parts:pins,strokes:path.strokes,
            arrows:const [],emphasized:end==null?const []:path.to(end),frame:frame,go:pick,name:describe);
    final list = step != null ? _walkPanel(step,conflict) : active != null ? _pointActions(active) : SingleChildScrollView(padding:const EdgeInsets.fromLTRB(16,16,16,20),
        child:Column(crossAxisAlignment:CrossAxisAlignment.stretch,children:[
      Text(title,style:Theme.of(context).textTheme.titleLarge),
      if (info.tag.trim().isNotEmpty)
        if (info.lineContext(info.tag, pl) case final line?) Text(line),
      if (info.pipeFluidCode.isNotEmpty)
        Text('${tr('Kod medium', 'Fluid code')} · ${info.pipeFluidCode} (${info.fluidSource(pl)})'),
      if (conflict && !model)
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: FilledButton.tonalIcon(
            key: const ValueKey('photo-path-dispute'),
            style: FilledButton.styleFrom(
              foregroundColor: Theme.of(context).colorScheme.onErrorContainer,
              backgroundColor: Theme.of(context).colorScheme.errorContainer,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            ),
            onPressed: () => selectEnd(end?.disputed.isNotEmpty == true ? i! : conflictIndex),
            icon: const Icon(Icons.compare_arrows),
            label: Text(tr('Sprzeczne strzałki · porównaj', 'Arrows disagree · compare')),
          ),
        )
      else if (marks == 0 && unclear.isEmpty)
        Text(tr('Kierunek do sprawdzenia na rysunku.', 'Check the direction on the drawing.')),
      const SizedBox(height:4),
      if (conflict)
        Text(tr('Zaznaczone odcinki · ${path.strokes.length}', 'Highlighted sections · ${path.strokes.length}'))
      else
        Text(tr('Odcinki rur · ${path.strokes.length}    Strzałki · $marks','Pipe sections · ${path.strokes.length}    Arrows · $marks')),
      if (!model && ordered.isNotEmpty)
        Padding(padding:const EdgeInsets.only(top:8),child:FilledButton.tonalIcon(
          key:const ValueKey('pid-path-start'),
          icon:const Icon(Icons.route_outlined),
          label:Text(tr('Krok po kroku','Step by step')),
          onPressed:()=>walkTo(math.max(0, ordered.indexOf(end?.last ?? widget.initial))),
        )),
      if (unclear.length > 1)
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: FilledButton.tonalIcon(
            key: const ValueKey('photo-path-unknowns'),
            onPressed: () => setState(() {
              model = false;
              previousUnknown = null;
              reviewingManual = false;
              reviewing = 0;
            }),
            icon: const Icon(Icons.find_in_page_outlined),
            label: Text(tr('Nieczytelne strzałki · ${unclear.length}',
                'Unreadable arrows · ${unclear.length}')),
          ),
        )
      else if (unclear.length == 1)
        OutlinedButton.icon(
          key: const ValueKey('photo-path-unreadable-0'),
          onPressed: () => _zoomArrow(unclear.single, -1),
          icon: const Icon(Icons.help_outline),
          label: Text(tr('Kierunek nieustalony · sprawdź', 'Direction unknown · check')),
        ),
      if (!conflict && widget.saveArrow != null && manual.length > 1)
        TextButton.icon(
          key: const ValueKey('photo-path-manuals'),
          onPressed: () => setState(() {
            model = false;
            previousUnknown = null;
            reviewingManual = true;
            reviewing = 0;
          }),
          icon: const Icon(Icons.edit_outlined),
          label: Text(tr('Wpisane kierunki · ${manual.length}', 'Recorded directions · ${manual.length}')),
        )
      else if (!conflict && widget.saveArrow != null)
        for (final (index, section) in manual.indexed)
          TextButton.icon(
            key: ValueKey('photo-path-manual-$index'),
            onPressed: () => _zoomArrow(section, -1),
            icon: const Icon(Icons.edit_outlined),
            label: Text('${tr('Wpis użytkownika','User entry')} · ${section.info.flowMark!.direction(Offset.zero, _arrowDelta(section), pl)}'),
          ),
      if(!verified)Padding(padding:const EdgeInsets.only(top:6),child:Text(
          tr('Przebieg odczytany ze zdjęcia. Porównaj zaznaczenie z linią na papierze.',
             'Path read from the photo. Check the highlight against the printed line.'))),
      const SizedBox(height:14),
      if(path.ends.isEmpty)Text(tr('W obrębie tego przebiegu nie wskazano osobnego zakończenia.','No separate end was identified on this path.')),
      for(final (n,e) in path.ends.indexed) ...[
        ListTile(
        key:ValueKey('photo-path-end-$n'),selected:i==n,
        contentPadding:const EdgeInsets.symmetric(horizontal:6),
        leading:CircleAvatar(radius:14,child:Text('${n+1}')),title:Text(endName(e)),
        subtitle:Text([
          if(e.component?.info.dn.isNotEmpty==true && e.component!.info.dnOrigin!='conflict')'DN ${e.component!.info.dn}',
          if (arrowAt(e) case final text? when e.reason != PidPathBreak.arrows) text,
          if(e.component==null && !e.junction)tr('Dalszy przebieg do ustalenia','Further route unknown'),
          if(e.reason case final reason?) breakDescription(reason)
          else if(e.junction)tr('Porównaj odgałęzienia na rysunku','Check the branches on the drawing')
        ].join(' · ')),trailing:Icon(i==n?Icons.my_location:Icons.chevron_right),
        onTap: () {
          if (i == n && e.disputed.isNotEmpty) {
            setState(() => selected = null);
          } else {
            selectEnd(n);
          }
        }),
      if(i == n && end!=null)...[
        if (end.nearby.isNotEmpty && !model) KeyedSubtree(key:_comparison,child:compare(end))
        else Divider(key:_stopActions),
        if(end.component!=null) FilledButton.tonalIcon(key:const ValueKey('photo-path-open-part'),
          onPressed:()=>Navigator.pop(context,end.component),icon:const Icon(Icons.info_outline),
          label:Text(tr('Otwórz kartę elementu','Open component card'))),
        TextButton.icon(onPressed:()=>showOwnerBoundDialog<void>(context:context,builder:(_)=>PidPartLocation(drawing:widget.drawing,
            turns:widget.turns,region:end.component?.info.evidence??Rect.fromCircle(center:end.position,radius:4),title:endName(end))),
          icon:const Icon(Icons.my_location),label:Text(tr('Miejsce na całym arkuszu','Locate on full sheet')))
      ],
      ]
    ]));
    return PopScope(
      canPop: overview,
      onPopInvokedWithResult: (popped, _) {
        if (!popped && !overview) back();
      },
      child: Dialog.fullscreen(child:Scaffold(appBar: workshopAppBar(context,
      leading: overview ? const CloseButton() : BackButton(onPressed: back),
      title:Text(step != null ? tr('Krok po kroku','Step by step') : active == null ? tr('Przebieg rury','Pipe path') :
          reviewingManual ? tr('Wpisane kierunki', 'Recorded directions') :
          tr('Nieczytelne strzałki','Unreadable arrows')),actions:[
        if (step != null) IconButton(
          key: const ValueKey('pid-path-original'),
          tooltip: originalOnly ? tr('Pokaż zaznaczenie','Show highlight') : tr('Pokaż oryginał','Show original'),
          icon:Icon(originalOnly ? Icons.visibility_off_outlined : Icons.visibility_outlined),
          onPressed:()=>setState(()=> originalOnly = !originalOnly)),
        if (overview && widget.allowModel) TextButton.icon(key:const ValueKey('photo-path-mode'),onPressed:()=>setState(()=>model=!model),
            icon:Icon(model?Icons.map_outlined:Icons.view_in_ar_outlined),label:Text(model?tr('Rysunek','Drawing'):'3D'))]),
      body:SafeArea(child:LayoutBuilder(builder:(ctx,box){
        if(box.maxWidth >= 720 && box.maxWidth > box.maxHeight || box.maxWidth>=550 && box.maxHeight<430){
          return Row(children:[Expanded(child:map),SizedBox(width:math.min(356,box.maxWidth*.42),child:list)]);
        }
        return Column(children:[SizedBox(height:math.min(box.maxWidth*.75,box.maxHeight*.48),child:map),Expanded(child:list)]);
      })))));
  }
}
