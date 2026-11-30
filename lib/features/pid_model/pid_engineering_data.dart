enum PidMeasure {
  plateHeight('Wysokość płyty', 'Plate height'),
  plateWidth('Szerokość płyty', 'Plate width'),
  tubeLength('Długość rury wiązki', 'Tube length'),
  cylinderLength('Długość części cylindrycznej', 'Cylinder length'),
  shellNominalDiameter('Średnica nominalna korpusu', 'Nominal body diameter'),
  chamberNominalDiameter('Średnica nominalna komory', 'Nominal chamber diameter'),
  chamberLength('Długość komory', 'Chamber length'),
  chamberHeight('Wysokość komory', 'Chamber height'),
  chamberInsideDiameter('Średnica wewnętrzna komory', 'Chamber inside diameter'),
  sectionHeight('Wysokość sekcji', 'Section height'),
  sectionInsideDiameter('Średnica wewnętrzna sekcji', 'Section inside diameter');

  const PidMeasure(this.pl, this.en);
  final String pl, en;
}

class PidDimension {
  const PidDimension(this.measure, this.value, this.unit, this.sourceId);
  final PidMeasure measure;
  final double value;
  final String unit, sourceId;
  double get mm =>
      value *
      (unit == 'm'
          ? 1000
          : unit == 'cm'
              ? 10
              : 1);
  String display(bool pl) {
    final s = value == value.truncateToDouble() ? value.toInt().toString() : value.toString();
    return '${pl ? s.replaceAll(".", ",") : s} $unit';
  }

  Map<String, dynamic> json() =>
      {'measure': measure.name, 'value': value, 'unit': unit, 'source': sourceId};
  factory PidDimension.read(Map m) => PidDimension(PidMeasure.values.byName(m['measure']),
      (m['value'] as num).toDouble(), m['unit'], m['source']);
}

class PidPortReference {
  const PidPortReference(this.id, this.tag, this.dn, this.lines,{this.onSymbol});
  /// Relative to the photographed component's evidence box, in its source orientation.
  final ({double x,double y})? onSymbol;
  String location(bool pl) {
    final p=onSymbol;
    if(id=='blockStart')return pl?'Strona zaworu zwrotnego':'Check-valve side';
    if(id=='blockEnd')return pl?'Strona regulacji':'Regulating side';
    if(p==null)return tag;
    if ((p.y-.5).abs()<.055 && (p.x-.5).abs()>.35) {
      return p.x<.5 ? (pl?'Lewe':'Left') : (pl?'Prawe':'Right');
    }
    if ((p.x-.5).abs()<.055 && (p.y-.5).abs()>.35) {
      return p.y<.5 ? (pl?'Górne':'Upper') : (pl?'Dolne':'Lower');
    }
    return switch((p.y<.5,p.x<.5)) {
      (true,true)=>pl?'Lewe górne':'Upper left',(true,false)=>pl?'Prawe górne':'Upper right',
      (false,true)=>pl?'Lewe dolne':'Lower left',(false,false)=>pl?'Prawe dolne':'Lower right',
    };
  }
  final String id, tag, dn;
  final List<String> lines;
  Map<String, dynamic> json() => {'id': id, 'tag': tag, 'dn': dn, 'lines': lines, if(onSymbol case final p?) 'position':[p.x,p.y]};
  factory PidPortReference.read(Map m) =>
      PidPortReference(m['id'], m['tag'], m['dn'], (m['lines'] as List).cast<String>(),
      onSymbol:switch(m['position']){
        [num x,num y] when x.isFinite && y.isFinite && x>=0 && x<=1 && y>=0 && y<=1=>(x:x.toDouble(),y:y.toDouble()),_=>null
      });
}

class PidEquipmentReference {
  const PidEquipmentReference(this.file, this.id, this.ports, this.dimensions,
      {this.fromPhoto = false});
  bool get opposedPortsOnSymbol => fromPhoto && ports.length==2 &&
      ports.any((p)=>p.id=='symbolStart' && p.onSymbol!=null) &&
      ports.any((p)=>p.id=='symbolEnd' && p.onSymbol!=null);
  final bool fromPhoto;
  final String file, id;
  final List<PidPortReference> ports;
  final List<PidDimension> dimensions;
  double? mm(PidMeasure measure) {
    final values = dimensions.where((d) => d.measure == measure).map((d) => d.mm).toSet();
    return values.length == 1 && values.single.isFinite && values.single > 0 ? values.single : null;
  }

  /// The two dimensions must describe the same vessel, in the same source.
  ({PidDimension diameter, PidDimension length})? get cylindricalBody {
    PidDimension? own(PidMeasure kind) => dimensions
        .where((d) => d.sourceId == id && d.measure == kind && d.mm.isFinite && d.mm > 0)
        .singleOrNull;
    final diameter = own(PidMeasure.shellNominalDiameter);
    final length = own(PidMeasure.cylinderLength);
    return diameter == null || length == null ? null : (diameter: diameter, length: length);
  }

  Map<String, dynamic> json() => {
        'file': file,
        if (fromPhoto) 'origin': 'photo',
        'id': id,
        'ports': ports.map((p) => p.json()).toList(),
        'dimensions': dimensions.map((d) => d.json()).toList()
      };
  factory PidEquipmentReference.read(Map m) => PidEquipmentReference(
      m['file'],
      m['id'],
      (m['ports'] as List).cast<Map>().map(PidPortReference.read).toList(),
      (m['dimensions'] as List).cast<Map>().map(PidDimension.read).toList(),
      fromPhoto: m['origin'] == 'photo');
}

/// An immediate process connection recorded in a Proteus segment. A node
/// index is present only when the export explicitly identifies that port.
class PidDrawingLink {
  const PidDrawingLink(this.itemId, this.segmentId, this.route, {this.node, this.dn = ''});
  final String itemId, segmentId, route, dn;
  final int? node;
  Map<String, dynamic> json() => {
        'item': itemId,
        'segment': segmentId,
        'route': route,
        if (node != null) 'node': node,
        if (dn.isNotEmpty) 'dn': dn,
      };
  factory PidDrawingLink.read(Map m) => PidDrawingLink(m['item'], m['segment'], m['route'],
      node: m['node'] as int?, dn: m['dn'] ?? '');
}

/// A process line may resume elsewhere on this sheet or on a different sheet.
/// Local XML object IDs have file scope. Persistent IDs require their namespace.
class PidContinuation {
  const PidContinuation({this.number='', this.direction='', this.drawing='', this.connector='',
    this.localId='', this.namespace='', this.targetId='', this.targetNamespace='', this.objectId=''});
  final String number, direction, drawing, connector;
  final String localId, namespace, targetId, targetNamespace, objectId;

  bool get hasTarget => drawing.isNotEmpty || connector.isNotEmpty || objectId.isNotEmpty ||
      (targetId.isNotEmpty && targetNamespace.isNotEmpty);

  Map<String,String> json() => {
    if(number.isNotEmpty) 'number':number,
    if(direction.isNotEmpty) 'direction':direction,
    if(drawing.isNotEmpty) 'drawing':drawing,
    if(connector.isNotEmpty) 'connector':connector,
    if(localId.isNotEmpty) 'localId':localId,
    if(namespace.isNotEmpty) 'namespace':namespace,
    if(targetId.isNotEmpty) 'targetId':targetId,
    if(targetNamespace.isNotEmpty) 'targetNamespace':targetNamespace,
    if(objectId.isNotEmpty) 'objectId':objectId,
  };
  factory PidContinuation.read(Map m) => PidContinuation(
    number:m['number'] as String? ?? '', direction:m['direction'] as String? ?? '',
    drawing:m['drawing'] as String? ?? '', connector:m['connector'] as String? ?? '',
    localId:m['localId'] as String? ?? '', namespace:m['namespace'] as String? ?? '',
    targetId:m['targetId'] as String? ?? '', targetNamespace:m['targetNamespace'] as String? ?? '',
    objectId:m['objectId'] as String? ?? '');
}

class PidDrawingReference {
  const PidDrawingReference(this.file, this.id, this.type,
      {this.connectorOutline=const [],this.continuation, this.ownerId = '', this.symbolAxis = false, this.portSizes = const [],
      this.routes = const [],
      this.sizeCodes = const [],
      this.links = const []});
  final String file, id, type, ownerId;
  final bool symbolAxis;
  final PidContinuation? continuation;
  final List<(double,double)> connectorOutline;
  final List<String> portSizes, routes, sizeCodes;
  final List<PidDrawingLink> links;
  Map<String, dynamic> json() => {
        'file': file,
        'id': id,
        'type': type,
        if(ownerId.isNotEmpty) 'ownerId':ownerId,
        if(symbolAxis) 'symbolAxis':true,
        if(continuation case final c?) 'continuation':c.json(),
        if(connectorOutline.isNotEmpty) 'connectorOutline':[for(final p in connectorOutline) [p.$1,p.$2]],
        if (links.isNotEmpty) 'links': [for (final link in links) link.json()],
        if (portSizes.isNotEmpty) 'portSizes': portSizes,
        if (sizeCodes.any((s) => s.isNotEmpty)) 'sizeCodes': sizeCodes,
        if (routes.isNotEmpty) 'routes': routes
      };
  factory PidDrawingReference.read(Map m) => PidDrawingReference(m['file'], m['id'], m['type'],
      connectorOutline:[for(final row in (m['connectorOutline'] as List? ?? const []))
          if(row case [final num x,final num y] when x.isFinite && y.isFinite) (x.toDouble(),y.toDouble())],
      continuation: m['continuation'] is Map ? PidContinuation.read(m['continuation']) : null,
      ownerId:m['ownerId'] as String? ?? '', symbolAxis:m['symbolAxis']==true,
      links: [
        for (final link in (m['links'] as List? ?? const []).whereType<Map>())
          PidDrawingLink.read(link)
      ],
      sizeCodes: (m['sizeCodes'] as List?)?.cast<String>() ?? const [],
      portSizes: (m['portSizes'] as List?)?.cast<String>() ?? const [],
      routes: (m['routes'] as List?)?.cast<String>() ?? const []);
}
