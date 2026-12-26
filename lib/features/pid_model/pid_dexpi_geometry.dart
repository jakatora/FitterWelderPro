part of 'pid_dexpi.dart';

typedef DexpiLayout = ({int anchors, int unplaced, List<PipeTrace> parts});
typedef DexpiComparison = ({DexpiDocumentData attributes, DexpiLayout? layout});

Offset? _xy(XmlElement? e) {
  final x = double.tryParse(e?.getAttribute('X') ?? ''),
      y = double.tryParse(e?.getAttribute('Y') ?? '');
  return x != null && y != null && x.isFinite && y.isFinite ? Offset(x, y) : null;
}

XmlElement? _child(XmlElement? e, String name) => e?.getElement(name);
Offset? _position(XmlElement e) => _xy(_child(e.getElement('Position'), 'Location'));
Offset _direction(XmlElement e) {
  final p = _xy(_child(e.getElement('Position'), 'Reference')) ?? const Offset(1, 0);
  return p.distance < 1e-8 ? const Offset(1, 0) : p / p.distance;
}

Iterable<XmlElement> _nodes(XmlElement e) => e
    .findElements('ConnectionPoints')
    .expand((b) => b.findElements('Node'))
    .where((n) => n.getAttribute('Type') == 'process');
/// Some Proteus authoring tools omit node types. On a declared nozzle, a
/// unique named node away from the insertion point can locate the outer end.
/// A loop with signal nodes or several distinct ports remains ambiguous.
XmlElement? _nozzleNode(XmlElement nozzle) {
  final nodes=nozzle.getElement('ConnectionPoints')?.findElements('Node').toList() ?? [];
  if(nodes.any((n)=>n.getAttribute('Type')?.isNotEmpty==true)) return _nodes(nozzle).singleOrNull;
  final origin=_position(nozzle);
  if(origin==null) return null;
  final tolerance=math.max(1e-10,origin.distance*1e-12);
  final away=nodes.where((n){
    final p=_position(n);
    return p!=null && (p-origin).distance>tolerance;
  }).toList();
  final port=away.singleOrNull;
  if(port==null || (port.getAttribute('Name')?.trim()??'').isEmpty) return null;
  return port;
}

String _id(XmlElement e) => e.getAttribute('ID') ?? '';
String _class(XmlElement e) => e.getAttribute('ComponentClass') ?? e.name.local;
List<String> _labelText(XmlElement e) => e
    .findElements('Label')
    .expand((l) => l.findElements('Text'))
    .map((t) => t.getAttribute('String') ?? '')
    .where((s) => s.isNotEmpty)
    .toList();

class _SheetProjection {
  const _SheetProjection(this.min, this.max, this.width, this.height, this.unit);
  final Offset min, max;
  final int width, height;
  final double unit; // Sheet coordinates per millimetre of symbolic detail.
  // A symbol without authored dimensions still needs a small clickable mark
  // on a drawing whose source unit may be a metre or an ångström.
  double get markerUnit => math.min(unit,(max-min).distance/190);
  Offset pixel(Offset p) => Offset(
      (p.dx - min.dx) * width / (max.dx - min.dx), (max.dy - p.dy) * height / (max.dy - min.dy));
  static _SheetProjection? from(XmlElement root, int w, int h) {
    final ds = root.findElements('Drawing');
    if (ds.length != 1 || w <= 0 || h <= 0) return null;
    final ext = ds.single.getElement('Extent');
    final min = _xy(_child(ext, 'Min')), max = _xy(_child(ext, 'Max'));
    if (min == null || max == null || max.dx <= min.dx || max.dy <= min.dy) return null;
    if ((((max.dx - min.dx) / (max.dy - min.dy)) / (w / h) - 1).abs() > .015) return null;
    final unit = switch (
        root.getElement('PlantInformation')?.getAttribute('Units')?.trim().toLowerCase()) {
      'm' || 'metre' || 'meter' => .001,
      'cm' || 'centimetre' || 'centimeter' => .1,
      'mm' || 'millimetre' || 'millimeter' => 1.0,
      'angstrom' || 'ångström' => 1e7,
      'in' || 'inch' || 'inches' => 1 / 25.4,
      'ft' || 'foot' || 'feet' => 1 / 304.8,
      _ => null
    };
    if (unit == null) return null;
    return _SheetProjection(min, max, w, h, unit);
  }

  int alignedLabels(XmlElement root, List<PidNote> notes) {
    final printed = <String, List<Offset>>{}, sources = <String, List<Offset>>{};
    for (final n in notes) {
      (printed[_printedKey(n.text)] ??= []).add(n.box.center);
    }
    final systems = root.findElements('PipingNetworkSystem');
    for (final item in [
      ...root.findElements('Equipment'),
      ...systems,
      ...systems.expand((s) => s.findElements('PipingNetworkSegment'))
    ]) {
      for (final label in item.findElements('Label')) {
        if (!{'EquipmentTagNameLabel', 'PipingNetworkSegmentLabel', 'PipingNetworkSystemLabel'}
            .contains(_class(label))) {
          continue;
        }
        for (final t in label.findElements('Text')) {
          final p = _position(t), key = _printedKey(t.getAttribute('String') ?? '');
          if (p == null || key.length < 4 || t.getAttribute('Justification') != 'CenterCenter') {
            continue;
          }
          (sources[key] ??= []).add(pixel(p));
        }
      }
    }
    final matched = <Offset>[];
    var shared = 0;
    final limit = math.max(4.0, math.max(width, height) * .008);
    for (final entry in sources.entries) {
      if (entry.value.length != 1) continue;
      final p = entry.value.single;
      final readings = printed[entry.key];
      if (readings == null) continue;
      shared++;
      if (readings.any((q) => (p - q).distance <= limit)) matched.add(p);
    }
    if (matched.length < 4 || matched.length < shared * .75) return 0;
    final xs = matched.map((e) => e.dx / width), ys = matched.map((e) => e.dy / height);
    if (xs.reduce(math.max) - xs.reduce(math.min) < .25 ||
        ys.reduce(math.max) - ys.reduce(math.min) < .12) {
      return 0;
    }
    // Reject readings that all lie on one horizontal, vertical or diagonal run.
    final first = matched.first;
    final far = matched.reduce((a, b) => (a - first).distance > (b - first).distance ? a : b);
    final axis = (far - first) / (far - first).distance;
    if (!matched.any((p) =>
        ((p - first).dx * axis.dy - (p - first).dy * axis.dx).abs() >
        math.min(width, height) * .06)) {
      return 0;
    }
    return matched.length;
  }
}

DexpiComparison compareDexpiSheet((Uint8List, String, int, int, List<PidNote>) input) {
  final root = _root(input.$1), attributes = _equipmentData(root, input.$2);
  final sheet = _SheetProjection.from(root, input.$3, input.$4);
  final anchors = sheet?.alignedLabels(root, input.$5) ?? 0;
  return (
    attributes: attributes,
    layout: sheet == null || anchors == 0
        ? null
        : _ProjectGeometry(root, input.$2, sheet, attributes).read(anchors)
  );
}

class _ProjectGeometry {
  _ProjectGeometry(this.root, this.file, this.sheet, this.attributes);
  final XmlElement root;
  final String file;
  final _SheetProjection sheet;
  final DexpiDocumentData attributes;
  final parts = <PipeTrace>[];
  final names = <String, String>{};
  final actuated = <String>{};
  final linkedRoutes = <String, Set<String>>{};
  final unique = <String, int>{};
  late final _DexpiConnections connections;
  int unplaced = 0;
  bool accepted(XmlElement e) => _id(e).isNotEmpty && unique[_id(e)] == 1;
  String name(String? id) => id == null ? '' : names[id] ?? id;
  PidDrawingReference ref(XmlElement e,
          {List<String> sizes = const [],
          List<String> codes = const [], bool symbolAxis = false,List<(double,double)> connectorOutline=const [],
          List<PidDrawingLink>? links}) =>
      PidDrawingReference(file, _id(e), _class(e),
          continuation:_continuation(e),connectorOutline:connectorOutline,
          ownerId:switch(e.parentElement){final parent? when accepted(parent)=>_id(parent),_=>''},
          links: links ?? connections.items[_id(e)] ?? const [],
          portSizes: sizes, symbolAxis:symbolAxis,
          sizeCodes: codes,
          routes: linkedRoutes[_id(e)]?.toList() ?? const []);
  void add(Offset a, Offset b, PidInfo info, [TraceInk ink = TraceInk.symbol]) {
    final p = sheet.pixel(a), q = sheet.pixel(b);
    if ((p - q).distance < .001 ||
        ![p, q].every((v) =>
            v.dx >= -.5 && v.dy >= -.5 && v.dx <= sheet.width + .5 && v.dy <= sheet.height + .5)) {
      unplaced++;
      return;
    }
    parts.add(PipeTrace(p.dx, p.dy, q.dx, q.dy, ink, info));
  }

  DexpiLayout read(int anchors) {
    final top = root.findElements('Equipment');
    // A chamber can be non-graphical. Include its located sections and keep their owner.
    final nested = <XmlElement, XmlElement>{
      for (final e in top)
        for (final child in e.findElements('Equipment'))
          if (_class(child) == 'ColumnSection' && _position(child) != null) child: e,
    };
    final equipment = [...top, ...nested.keys];
    final segments = root
        .findElements('PipingNetworkSystem')
        .expand((s) => s.findElements('PipingNetworkSegment'));
    final instruments = root.findElements('ProcessInstrumentationFunction');
    final flows = instruments.expand((i) => i.findElements('InformationFlow'));
    final objects = [
      ...equipment,
      ...equipment.expand((e) => e.findElements('Nozzle')),
      ...segments,
      ...segments.expand((s) => s.childElements.where((e) => {
            ..._segmentItems,
            'PipeFlowArrow',
            'PipeSlopeSymbol',
            'InsulationSymbol'
          }.contains(e.name.local))),
      ...instruments,
      ...flows
    ];
    for (final e in objects) {
      unique[_id(e)] = (unique[_id(e)] ?? 0) + 1;
    }
    connections = _DexpiConnections({for (final e in objects.where(accepted)) _id(e): e});
    for (final system in root.findElements('PipingNetworkSystem')) {
      final number = _field(system, 'LineNumberAssignmentClass');
      for (final s in system.findElements('PipingNetworkSegment').where(accepted)) {
        final route = routeName(s, number);
        connections.read(s, route);
        for (final c in s.findElements('Connection')) {
          for (final attribute in ['FromID', 'ToID']) {
            final id = c.getAttribute(attribute);
            if (id != null && unique[id] == 1) (linkedRoutes[id] ??= {}).add(route);
          }
        }
        for (final c in s.findElements('PipingComponent').where(accepted)) {
          (linkedRoutes[_id(c)] ??= {}).add(route);
        }
      }
    }
    for (final e in equipment.where(accepted)) {
      final tag = _equipmentTag(e);
      if (tag.isNotEmpty) names[_id(e)] = tag;
      for (final n in e.findElements('Nozzle').where(accepted)) {
        final port = _nozzleTag(n);
        if (port.isNotEmpty && tag.isNotEmpty) names[_id(n)] = '$tag / $port';
      }
    }
    for (final i in instruments.where(accepted)) {
      final tag = i.getAttribute('TagName')?.trim().isNotEmpty==true ? i.getAttribute('TagName')!.trim() : _labelText(i).join(' ');
      if (tag.isNotEmpty) names[_id(i)] = tag;
    }
    for (final seg in segments) {
      for (final c in seg.childElements.where((c)=>_segmentItems.contains(c.name.local) && accepted(c))) {
        final tag = _inlineTag(c);
        if (tag.isNotEmpty) names[_id(c)] = tag;
      }
    }
    for (final a in root.findElements('ActuatingSystem')) {
      final members = a.findElements('ActuatingSystemComponent');
      if (members.where((e) => _class(e) == 'ControlledActuator').length != 1) continue;
      final refs = members
          .where((e) => _class(e) == 'OperatedValveReference')
          .expand((e) => e.findElements('Association'))
          .where((r) => r.getAttribute('Type') == 'refers to')
          .map((r) => r.getAttribute('ItemID'))
          .nonNulls
          .toList();
      if (refs.length == 1) actuated.add(refs.single);
    }
    for (final e in equipment) {
      readEquipment(e, owner: nested[e]);
    }
    for (final system in root.findElements('PipingNetworkSystem')) {
      final number = _field(system, 'LineNumberAssignmentClass');
      for (final s in system.findElements('PipingNetworkSegment')) {
        readSegment(s, number);
      }
    }
    for (final i in instruments) {
      final p = _position(i);
      if (!accepted(i) || p == null) {
        unplaced++;
        continue;
      }
      final tag = name(_id(i));
      add(
          p - Offset(2 * sheet.markerUnit, 0),
          p + Offset(2 * sheet.markerUnit, 0),
          PidInfo(
              kind: PidKind.instrument,
              tag: tag,
              source: PidSource.engineering,
              drawingReference: ref(i)));
      for (final f in i.findElements('InformationFlow')) {
        if (!accepted(f)) {
          unplaced++;
          continue;
        }
        final conn = f.getElement('Connection');
        lines(
            f,
            (_) => PidInfo(
                kind: PidKind.instrumentLine,
                route: tag,
                from: name(conn?.getAttribute('FromID')),
                to: name(conn?.getAttribute('ToID')),
                source: PidSource.engineering,
                drawingReference: ref(f)),
            TraceInk.green);
      }
    }
    return (anchors: anchors, unplaced: unplaced, parts: parts);
  }

  Offset? nozzleEndpoint(XmlElement nozzle, XmlElement? node, Offset origin) {
    final raw=node==null?null:_position(node);
    if(raw==null || (sheet.pixel(raw)-sheet.pixel(origin)).distance<.05) return null;
    final extent=nozzle.getElement('Extent');
    final min=_xy(extent?.getElement('Min')),max=_xy(extent?.getElement('Max'));
    if(min!=null && max!=null && min!=max){
      final bounds=Rect.fromPoints(min,max);
      final checked=bounds.inflate(math.max(bounds.longestSide*.035,1e-9));
      if(!checked.contains(origin)) return null;
      if(checked.contains(raw)) return raw;
      // Some older COMOS exports mix an absolute insertion point with a
      // nozzle endpoint expressed as an already-rotated displacement. Accept
      // it only inside that nozzle's own extent and on its authored axis.
      final shifted=origin+raw, axis=_direction(nozzle);
      if(raw.distance>0 && checked.contains(shifted) &&
          (axis.dx*raw.dy-axis.dy*raw.dx).abs() <= .035*raw.distance) {
        return shifted;
      }
      return null;
    }
    return node!.getAttribute('Type')=='process' ||
        (sheet.pixel(raw)-sheet.pixel(origin)).distance<math.max(sheet.width,sheet.height)*.10?raw:null;
  }

  Offset? graphicalNozzleEnd(XmlElement nozzle, Offset origin) {
    // A conventional nozzle has a centreline from its insertion point to a
    // perpendicular cap line. Use a second outer cap only when it is parallel
    // and centred on the same axis. Text and unrelated outline edges do not
    // define a connection or the flow direction.
    final key=nozzle.getAttribute('ComponentName');
    final shape=root.findElements('ShapeCatalogue').expand((cat)=>cat.findElements('Nozzle'))
        .where((s)=>key!=null && s.getAttribute('ComponentName')==key).singleOrNull;
    final dir=_direction(nozzle), scale=nozzle.getElement('Scale');
    final sx=double.tryParse(scale?.getAttribute('X')??'1'),sy=double.tryParse(scale?.getAttribute('Y')??'1');
    if(sx==null || sy==null || !sx.isFinite || !sy.isFinite) return null;
    final pen=<(Offset,Offset)>[];
    for(final record in [nozzle,if(shape!=null)shape]){
      Offset locate(Offset q)=>record==nozzle?q:origin+dir*(q.dx*sx)+Offset(-dir.dy,dir.dx)*(q.dy*sy);
      for(final line in record.childElements.where((e)=>{'Line','PolyLine'}.contains(e.name.local))){
        final coords=line.findElements('Coordinate').map(_xy).toList();
        if(coords.length==2 && coords.every((p)=>p!=null)) pen.add((locate(coords.first!),locate(coords.last!)));
      }
    }
    final ends=<Offset>[];
    for(final (a,b) in pen){
      final span=(b-a).distance;
      if(span<=0) continue;
      final epsilon=span*.035;
      final tip=(a-origin).distance<=epsilon?b:(b-origin).distance<=epsilon?a:null;
      if(tip==null) continue;
      final axis=(tip-origin)/(tip-origin).distance;
      final caps=<double>[];
      for(final (c,d) in pen){
        final v=d-c, len=v.distance;
        if(len<span*.18 || len>span*2.2 || (axis.dx*v.dx+axis.dy*v.dy).abs()>.13*len) continue;
        final delta=(c+d)/2-origin;
        if((delta.dx*axis.dy-delta.dy*axis.dx).abs()>epsilon) continue;
        final u=delta.dx*axis.dx+delta.dy*axis.dy;
        if(u>=span*.94 && u<=span*1.7) caps.add(u);
      }
      if(caps.any((u)=>(u-span).abs()<epsilon*2)) ends.add(origin+axis*caps.reduce(math.max));
    }
    if(ends.isEmpty || ends.any((e)=>(sheet.pixel(e)-sheet.pixel(ends.first)).distance>.5)) return null;
    return ends.first;
  }

  void readEquipment(XmlElement e, {XmlElement? owner}) {
    final p = _position(e);
    if (p == null || !accepted(e)) {
      unplaced++;
      return;
    }
    final data = attributes.equipment.where((a) => a.data.id == _id(e)).singleOrNull;
    final kind = _equipmentKind(e) ?? PidKind.equipment;
    final dir = _direction(e);
    final shape = root
        .findElements('ShapeCatalogue')
        .expand((s) => s.findElements('Equipment'))
        .where((s) => s.getAttribute('ComponentName') == e.getAttribute('ComponentName'))
        .singleOrNull;
    final edges = <double>[];
    if (shape != null) {
      for (final line in shape.childElements.where((c)=>{'PolyLine','Line','Shape'}.contains(c.name.local))) {
        edges.addAll(line.findElements('Coordinate').map(_xy).nonNulls.map((v) => v.dx));
      }
      for (final circle in shape.findElements('Circle')) {
        final r = double.tryParse(circle.getAttribute('Radius') ?? ''), c = _position(circle);
        if (r != null && r.isFinite && r > 0 && c != null) edges.addAll([c.dx - r, c.dx + r]);
      }
    }
    final scale = double.tryParse(e.getElement('Scale')?.getAttribute('X') ?? '1');
    final a = edges.isNotEmpty && scale != null && scale.isFinite
        ? edges.reduce(math.min) * scale
        : -2.0 * sheet.unit;
    final b = edges.isNotEmpty && scale != null && scale.isFinite
        ? edges.reduce(math.max) * scale
        : 2.0 * sheet.unit;
    Rect? outline;
    if ({PidKind.tank, PidKind.processColumn, PidKind.columnSection}.contains(kind) &&
        shape != null &&
        dir.dx.abs() > .999 &&
        dir.dy.abs() < .001 &&
        scale != null) {
      final sy = double.tryParse(e.getElement('Scale')?.getAttribute('Y') ?? '1');
      if (sy != null && sy.isFinite && sy > 0) {
        final pts = [
          for (final line in shape.childElements.where((c)=>{'PolyLine','Line','Shape'}.contains(c.name.local)))
            ...line.findElements('Coordinate').map(_xy).nonNulls
        ];
        for (final curve in shape.findElements('TrimmedCurve')) {
          final circle = curve.getElement('Circle');
          if (circle == null) continue;
          final cc = _position(circle),
              radius = double.tryParse(circle.getAttribute('Radius') ?? ''),
              start = double.tryParse(curve.getAttribute('StartAngle') ?? ''),
              end = double.tryParse(curve.getAttribute('EndAngle') ?? '');
          if (cc == null ||
              radius == null ||
              radius <= 0 ||
              !radius.isFinite ||
              start == null ||
              end == null ||
              !start.isFinite ||
              !end.isFinite) {
            continue;
          }
          final sweep = (end - start) % 360;
          for (var i = 0; i <= 16; i++) {
            final theta = (start + sweep * i / 16) * math.pi / 180;
            pts.add(cc + Offset(math.cos(theta), math.sin(theta)) * radius);
          }
        }
        for (final local in pts) {
          final pos =
              sheet.pixel(p + dir * (local.dx * scale) + Offset(-dir.dy, dir.dx) * (local.dy * sy));
          final single = Rect.fromPoints(pos, pos);
          outline = outline?.expandToInclude(single) ?? single;
        }
      }
    }
    add(
        p + dir * a,
        p + dir * b,
        PidInfo(
            kind: kind,
            to: owner == null ? '' : name(_id(owner)),
            evidence: outline,
            tag: name(_id(e)),
            source: PidSource.engineering,
            drawingReference: ref(e),
            equipmentReference: data?.data));
    for (final n in e.findElements('Nozzle')) {
      final origin = _position(n);
      if (!accepted(n) || origin == null) {
        unplaced++;
        continue;
      }
      final node = _nozzleNode(n);
      final dn = _nozzleDn(n);
      final external = nozzleEndpoint(n,node,origin);
      final graphic = external==null ? graphicalNozzleEnd(n,origin) : null;
      final outer = external ?? graphic,
          port = data?.data.ports.where((a) => a.id == _id(n)).singleOrNull;
      // A manhole can have DN yet no located process endpoint. Keep it as a labelled access point.
      final anchorOnly = outer == null;
      add(
          origin,
          outer ?? origin + _direction(n) * (2 * sheet.markerUnit),
          PidInfo(
              kind: (n.getAttribute('ComponentName') == 'MANHOLE_SHAPE' || _class(n)=='Manhole')
                  ? PidKind.manhole
                  : anchorOnly
                      ? PidKind.drawingMark
                      : PidKind.nozzle,
              tag: _nozzleTag(n),
              to: name(_id(e)),
              route: port?.lines.length == 1 ? port!.lines.single : '',
              dn: dn,
              dnOrigin: dn.isEmpty ? '' : 'dexpi',
              original: n.getAttribute('ComponentName') ?? '',
              source: PidSource.engineering,
              drawingReference: ref(n, symbolAxis:graphic!=null, codes: [if (node != null) _sizeCode(node)])));
    }
  }

  void lines(XmlElement e, PidInfo Function(XmlElement) infoForLine, TraceInk ink) {
    for (final line in e.findElements('CenterLine')) {
      final info = infoForLine(line);
      final vertices = line.findElements('Coordinate').map(_xy).toList();
      if (vertices.length < 2 || vertices.any((p) => p == null)) {
        unplaced++;
        continue;
      }
      for (var i = 1; i < vertices.length; i++) {
        if ((vertices[i]! - vertices[i - 1]!).distance > .00001 * sheet.unit) {
          add(vertices[i - 1]!, vertices[i]!, info, ink);
        }
      }
    }
  }

  String routeName(XmlElement seg, String number) {
    final fluid = _field(seg, 'FluidCodeAssignmentClass');
    if (number.isNotEmpty) return [if (fluid.isNotEmpty) fluid, number].join(' ');
    final printed=_attribute(seg,'TagName');
    return printed.isEmpty?_id(seg):printed;
  }

  /// A catalogue can draw an arrow to the left and instantiate it mirrored
  /// or rotated. The body's X reference by itself does not give the arrowhead.
  Offset? arrowDirection(XmlElement mark) {
    final name=mark.getAttribute('ComponentName');
    final symbol=name==null?null:root.findElements('ShapeCatalogue')
        .expand((cat)=>cat.findElements('PipeFlowArrow'))
        .where((s)=>s.getAttribute('ComponentName')==name).singleOrNull;
    final candidates=<Offset>[];
    final source=symbol??mark;
    for (final line in source.childElements.where((e)=>{'Line','PolyLine','Shape'}.contains(e.name.local))) {
      final pts=line.findElements('Coordinate').map(_xy).toList();
      if(pts.length==4 && pts.first==pts.last) pts.removeLast();
      if(pts.length!=3 || pts.any((p)=>p==null)) continue;
      final p=pts.cast<Offset>();
      final closed=line.name.local=='Shape' || line.findElements('Coordinate').length==4;
      for(final i in closed?[0,1,2]:[1]) {
        final tip=p[i], a=p[(i+1)%3]-tip, b=p[(i+2)%3]-tip;
        if(a.distance==0 || b.distance==0)continue;
        final symmetry=math.min(a.distance,b.distance)/math.max(a.distance,b.distance);
        final dot=(a.dx*b.dx+a.dy*b.dy)/(a.distance*b.distance);
        if(symmetry<.92 || dot < -.72 || dot > .93)continue;
        final axis=-(a+b)/2;
        if(axis.distance<1e-8)continue;
        candidates.add(axis/axis.distance);
      }
    }
    if (candidates.isEmpty || candidates.any((d)=>(d-candidates.first).distance>.10)) return null;
    final local=candidates.first;
    if(symbol==null) return local;
    final transform=mark.getElement('Scale');
    final sx=double.tryParse(transform?.getAttribute('X')??'1'),sy=double.tryParse(transform?.getAttribute('Y')??'1');
    if(sx==null||sy==null||!sx.isFinite||!sy.isFinite||sx==0||sy==0)return null;
    final ref=_direction(mark);
    final v=ref*(sx*local.dx)+Offset(-ref.dy,ref.dx)*(sy*local.dy);
    return v.distance>1e-8 ? v/v.distance:null;
  }

  void readSegment(XmlElement seg, String number) {
    if (!accepted(seg)) {
      unplaced++;
      return;
    }
    final fluid = _field(seg, 'FluidCodeAssignmentClass'),
        spec = _field(seg, 'PipingClassCodeAssignmentClass');
    final route = routeName(seg, number);
    final dn = _dn(seg) ?? '', label = _labelText(seg).firstOrNull ?? route;
    final con = seg.findElements('Connection').singleOrNull;
    final from = name(con?.getAttribute('FromID')), to = name(con?.getAttribute('ToID'));
    final ink = switch (fluid.toUpperCase()) {
      'WKA' => TraceInk.blue,
      'WKB' => TraceInk.green,
      _ => TraceInk.olive
    };
    lines(
        seg,
        (line) => PidInfo(
            kind: PidKind.pipe,
            tag: route,
            route: route,
            dn: dn,
            dnOrigin: dn.isEmpty ? '' : 'dexpi',
            original: label,
            from: from,
            to: to,
            pipeReference: PidPipeReference(file, _id(seg), label, spec, fluid),
            drawingReference: ref(seg, codes: [_sizeCode(seg)], links: connections.pipes[line]),
            source: PidSource.engineering),
        ink);
    for (final c in seg.childElements) {
      switch (c.name.local) {
        case 'PipingComponent':
        case 'PipeOffPageConnector':
        case 'PipeConnectorSymbol':
          inline(c, route);
          break;
        case 'PipeFlowArrow':
        case 'PipeSlopeSymbol':
        case 'InsulationSymbol':
          final p = _position(c);
          if (p == null || !accepted(c)) {
            unplaced++;
            break;
          }
          final arrow=c.name.local=='PipeFlowArrow'?arrowDirection(c):null;
          final dir = arrow??_direction(c);
          add(
              p - dir * (1.7 * sheet.unit),
              p + dir * (1.7 * sheet.unit),
              PidInfo(
                  kind: arrow!=null ? PidKind.flowArrow : PidKind.drawingMark,
                  original: c.name.local,
                  route: route,
                  source: PidSource.engineering,
                  drawingReference: ref(c)));
      }
    }
  }

  /// Use the outlined flag actually drawn by the designer, including an inlet
  /// pointing left, a mirrored outlet, or a plain rectangular connector.
  ({Offset a,Offset b,List<(double,double)> outline})? connectorProfile(XmlElement item,Offset center) {
    final name=item.getAttribute('ComponentName');
    final definitions=root.findElements('ShapeCatalogue').expand((cat)=>cat.findElements(item.name.local))
        .where((d)=>name!=null && d.getAttribute('ComponentName')==name).toList();
    if(definitions.length>1) return null;
    final source=definitions.singleOrNull ?? item;
    final scale=item.getElement('Scale'), axis=_direction(item);
    final sx=double.tryParse(scale?.getAttribute('X') ?? '1'),sy=double.tryParse(scale?.getAttribute('Y') ?? '1');
    if(sx==null || sy==null || !sx.isFinite || !sy.isFinite || sx==0 || sy==0)return null;
    Offset map(Offset q)=>identical(source,item)?q:center+axis*(q.dx*sx)+Offset(-axis.dy,axis.dx)*(q.dy*sy);
    final points=<Offset>[], edges=<int,Set<int>>{};
    int vertex(Offset p){
      final idx=points.indexWhere((q)=>(sheet.pixel(p)-sheet.pixel(q)).distance<.04);
      if(idx>=0)return idx;
      points.add(p);
      return points.length-1;
    }
    for(final line in source.childElements.where((e)=>{'PolyLine','Line','Shape'}.contains(e.name.local))){
      final path=line.findElements('Coordinate').map(_xy).toList();
      if(path.any((p)=>p==null) || path.length>40) return null;
      if(line.name.local=='Shape' && path.isNotEmpty) path.add(path.first);
      final idx=path.cast<Offset>().map(map).map(vertex).toList();
      for(var i=1;i<idx.length;i++){
        final a=idx[i-1],b=idx[i];
        if(a==b)continue;
        (edges[a]??={}).add(b); (edges[b]??={}).add(a);
      }
      if(points.length>40)return null;
    }
    if(points.length<3 || edges.length!=points.length || edges.values.any((e)=>e.length!=2))return null;
    final ordered=<Offset>[],seen=<int>{};
    var previous=-1,current=0;
    while(seen.add(current)){
      ordered.add(points[current]);
      final next=edges[current]!.firstWhere((n)=>n!=previous);
      previous=current;
      current=next;
    }
    if(current!=0 || seen.length!=points.length)return null;
    final box=ordered.skip(1).fold(Rect.fromPoints(ordered.first,ordered.first),
        (bounds,p)=>bounds.expandToInclude(Rect.fromPoints(p,p)));
    if(box.shortestSide<=0)return null;
    final horizontal=box.width>=box.height;
    final a=horizontal?box.centerLeft:box.topCenter,b=horizontal?box.centerRight:box.bottomCenter;
    final first=sheet.pixel(a),delta=sheet.pixel(b)-first;
    final length=delta.distance;
    if(length<.1)return null;
    final unit=delta/length;
    final outline=<(double,double)>[];
    for(final q in ordered){
      final d=sheet.pixel(q)-first;
      outline.add(((d.dx*unit.dx+d.dy*unit.dy)*100/length-50,
          (unit.dx*d.dy-unit.dy*d.dx)*100/length));
    }
    return (a:a,b:b,outline:outline);
  }

  void inline(XmlElement c, String route) {
    final center = _position(c);
    if (center == null || !accepted(c)) {
      unplaced++;
      return;
    }
    final cls = _class(c), nodes = _nodes(c).toList(), dir = _direction(c);
    final ends = nodes.map(_position).toList(), sizes = nodes.map((n) => _dn(n) ?? '').toList();
    // A vendor shape name may refine an OperatedValve. A diaphragm actuator
    // on, for example, a globe valve describes the drive only.
    final drawingName = (c.getAttribute('ComponentName') ?? '').trim().toUpperCase();
    final diaphragm = cls == 'OperatedValve' &&
        {'DIAPHRAGM_VALVE', 'DIAPHRAGM_VALVE_SHAPE', 'MEMBRANVENTIL'}.contains(drawingName);
    final (kind,type) = _inlineClass(c, diaphragm);
    final uniform=_inlineDn(c);
    Offset a = center - dir * (2 * sheet.unit), b = center + dir * (2 * sheet.unit);
    var mirrored = false;
    if (ends.length >= 2 &&
        ends[0] != null &&
        ends[1] != null &&
        (ends[1]! - ends[0]!).distance > .005 * sheet.unit) {
      a = ends[0]!;
      b = ends[1]!;
      if (type == ValveType.safety) {
        b = center + (center - a);
      }
    } else if (kind == PidKind.tee &&
        ends.length >= 2 &&
        ends[0] != null &&
        ends[1] != null &&
        (ends[1]! - ends[0]!).distance > 0) {
      final axis = (ends[1]! - ends[0]!) / (ends[1]! - ends[0]!).distance;
      a = center - axis * (1.35 * sheet.unit);
      b = center + axis * (1.35 * sheet.unit);
    }
    final profile=kind==PidKind.offPage?connectorProfile(c,center):null;
    if(profile!=null) {a=profile.a;b=profile.b;}
    final branch = type == ValveType.safety
        ? ends.elementAtOrNull(1)
        : kind == PidKind.tee
            ? ends.elementAtOrNull(2)
            : null;
    if (branch != null) {
      final span = sheet.pixel(b) - sheet.pixel(a), v = sheet.pixel(branch) - sheet.pixel(center);
      mirrored = span.dx * v.dy - span.dy * v.dx < 0;
    }
    add(
        a,
        b,
        PidInfo(
            kind: kind,
            valveType: type,
            drive: actuated.contains(_id(c)) ? ValveDrive.actuator : ValveDrive.unknown,
            tag: _inlineTag(c),
            route: route,
            dn: uniform,
            dnOrigin: uniform.isEmpty ? '' : 'dexpi',
            mirrored: mirrored,
            source: PidSource.engineering,
            drawingReference: ref(c, sizes: sizes, codes: nodes.map(_sizeCode).toList(),
                connectorOutline:profile?.outline ?? const [])));
  }
}
