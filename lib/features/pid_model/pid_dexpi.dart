import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui';
import 'dart:math' as math;
import 'package:xml/xml.dart';
import 'pid_info.dart';
import 'pid_engineering_data.dart';
import 'pid_reader.dart';
import 'pid_project.dart' show PidNote, printedLineId;
part 'pid_dexpi_geometry.dart';
part 'pid_dexpi_connections.dart';
part 'pid_dexpi_sheet.dart';
part 'pid_dexpi_register.dart';
part 'pid_dexpi_continuation.dart';

class DexpiPipe {
  const DexpiPipe(this.id, this.label, this.dn, this.fluidCode, this.pipingClass);
  final String id, label, dn, fluidCode, pipingClass;
}

XmlElement _root(Uint8List data) {
  if (data.length > maxDrawingBytes) throw const FormatException('size');
  final text = utf8.decode(data);
  if (RegExp(r'<!DOCTYPE|<!ENTITY', caseSensitive: false).hasMatch(text)) {
    throw const FormatException('xml');
  }
  final root = XmlDocument.parse(text).rootElement;
  if (root.name.local != 'PlantModel') throw const FormatException('dexpi');
  return root;
}

Iterable<XmlElement> _fields(XmlElement item) => item
    .findElements('GenericAttributes')
    .where((g) => g.getAttribute('Set') == 'DexpiAttributes')
    .expand((g) => g.findElements('GenericAttribute'));

Set<String> _values(XmlElement item, String key) => _fields(item)
    .where((e) => e.getAttribute('Name') == key)
    .map((e) => e.getAttribute('Value')?.trim())
    .nonNulls
    .where((s) => s.isNotEmpty)
    .toSet();

String _field(XmlElement item, String key) {
  final values = _values(item, key);
  return values.length == 1 ? values.single : '';
}

typedef _NominalSize=({String? value,bool conflict});
String? _dn(XmlElement item)=>_readDn(item).value;

_NominalSize _readDn(XmlElement item) {
  const unknown=(value:null,conflict:false), invalid=(value:null,conflict:true);
  final representations = _values(item, 'NominalDiameterRepresentationAssignmentClass');
  final sizes = _values(item, 'NominalDiameterNumericalValueRepresentationAssignmentClass');
  final types = _values(item, 'NominalDiameterTypeRepresentationAssignmentClass');
  if (types.any((t) => t.toUpperCase() != 'DN')) return invalid;
  final explicit = RegExp(r'^DN\s*0*([1-9]\d{0,3})$', caseSensitive: false);
  final digits = RegExp(r'^0*([1-9]\d{0,3})(?:\.0+)?$');
  final values = <String>{};
  // Older Proteus exports store the declared nominal size directly on the
  // part. Only an explicit nominal field with a metric unit or DN label
  // qualifies; a generic "Size", wall thickness or inch value does not.
  final nominal=[
    ...item.findElements('NominalDiameter'),
    for(final group in item.findElements('GenericAttributes'))
      ...group.findElements('GenericAttribute').where((f)=>f.getAttribute('Name')=='NominalDiameter'),
  ];
  for (final field in nominal) {
    final text=field.getAttribute('Value')?.trim() ?? '';
    if(text.isEmpty) continue;
    final unit=field.getAttribute('Units')?.trim().toLowerCase() ?? '';
    if(unit.isNotEmpty && !{'mm','millimetre','millimeter'}.contains(unit)) return invalid;
    final value=explicit.firstMatch(text)?.group(1) ??
        (unit.isEmpty?null:digits.firstMatch(text)?.group(1));
    if(value==null)return invalid;
    values.add(value);
  }
  // Qualified DEXPI enum literals can carry the size even when the printable
  // representation is empty. A contradictory numeric value remains unresolved.
  for (final field in _fields(item).where((f) => f.getAttribute('Name') == 'NominalDiameterStandardSpecialization')) {
    final name=field.getAttribute('Value') ?? '';
    final uri=field.getAttribute('ValueURI') ?? '';
    if (name.isEmpty && uri.isEmpty) continue;
    final token=uri.isEmpty ? name : uri.split('/').last;
    if (name.isNotEmpty && token!=name) return invalid;
    final size=RegExp(r'^(?:Din2448|Iso6708)ObjectDn([1-9]\d{0,3})$').firstMatch(token);
    if (size!=null) values.add(size[1]!);
  }
  for (final s in representations) {
    final n = explicit.firstMatch(s)?.group(1);
    if (n == null) return invalid;
    values.add(n);
  }
  if (representations.isEmpty && types.isEmpty && values.isEmpty) return unknown;
  for (final s in sizes) {
    final n = digits.firstMatch(s)?.group(1);
    if (n == null) return invalid;
    values.add(n);
  }
  return values.length>1 ? invalid : (value:values.singleOrNull,conflict:false);
}

String _sizeCode(XmlElement node) {
  if (_dn(node) != null) return '';
  final representations = _values(node, 'NominalDiameterRepresentationAssignmentClass');
  final sizes = _values(node, 'NominalDiameterNumericalValueRepresentationAssignmentClass');
  final types = _values(node, 'NominalDiameterTypeRepresentationAssignmentClass');
  if (representations.length > 1 || sizes.length > 1 || types.length > 1) return '';
  // Preserve the original numeric code, including leading zeroes. A project can omit its system.
  return [
    if (types.isNotEmpty) types.single,
    if (sizes.isNotEmpty) sizes.single else if (representations.isNotEmpty) representations.single
  ].join(' ');
}

List<DexpiPipe> readDexpiPipeLabels(Uint8List data) => _pipeLabels(_root(data));

List<DexpiPipe> _pipeLabels(XmlElement root) {
  final systems = root.findElements('PipingNetworkSystem');
  final rows = <DexpiPipe>[];
  for (final system in systems) {
    for (final item in [system, ...system.findElements('PipingNetworkSegment')]) {
      final id = item.getAttribute('ID');
      if (id == null || id.isEmpty) continue;
      final dn = _dn(item);
      if (dn == null) continue;
      final fluid = _field(item, 'FluidCodeAssignmentClass'),
          spec = _field(item, 'PipingClassCodeAssignmentClass');
      for (final label in item.findElements('Label')) {
        for (final t in label.findElements('Text')) {
          final printed = t.getAttribute('String')?.trim();
          if (printed == null || printed.isEmpty) continue;
          rows.add(DexpiPipe(id, printed, dn, fluid, spec));
        }
      }
    }
  }
  return rows;
}

typedef DexpiEquipment = ({String tag, PidKind kind, PidEquipmentReference data});
String _equipmentTag(XmlElement e) {
  final values = _values(e, 'TagNameAssignmentClass');
  if (values.length > 1) return '';
  return values.singleOrNull ?? e.getAttribute('TagName')?.trim() ?? '';
}

String _inlineTag(XmlElement part) {
  final connector=_continuation(part);
  if (connector != null && connector.number.isNotEmpty) return connector.number;
  final names=_values(part,'PipingComponentNumberAssignmentClass');
  if(names.length>1) return '';
  return names.singleOrNull ?? part.getAttribute('TagName')?.trim() ?? '';
}

String _nozzleTag(XmlElement nozzle) {
  final names=_values(nozzle,'SubTagNameAssignmentClass');
  if(names.length>1) return '';
  return names.singleOrNull ?? nozzle.getAttribute('TagName')?.trim() ?? '';
}

String _nozzleDn(XmlElement nozzle) {
  final node=_nozzleNode(nozzle);
  final sources=[_readDn(nozzle),if(node!=null)_readDn(node)];
  if(sources.any((s)=>s.conflict))return '';
  return sources.map((s)=>s.value).nonNulls.toSet().singleOrNull ?? '';
}

String _inlineDn(XmlElement item){
  final own=_readDn(item),ports=_nodes(item).map(_readDn).toList();
  if(own.conflict || ports.any((s)=>s.conflict))return '';
  final sizes={if(own.value!=null)own.value!,for(final p in ports)if(p.value!=null)p.value!};
  if(own.value==null && ports.any((p)=>p.value==null))return '';
  return sizes.singleOrNull ?? '';
}

PidKind? _equipmentKind(XmlElement e) => switch (_class(e)) {
  'PlateHeatExchanger' => PidKind.plateExchanger,
  'TubularHeatExchanger' || 'ShellAndTubeHeatExchanger' => PidKind.tubeExchanger,
  'PlateAndShellHeatExchanger' => PidKind.shellPlate,
  'CentrifugalPump' => PidKind.pump,
  'ReciprocatingPump' => PidKind.reciprocatingPump,
  'ProcessColumn' => PidKind.processColumn,
  'ColumnSection' => PidKind.columnSection,
  'Tank' || 'VesselWithDishedHeadsWithOptionalAgitator' => PidKind.tank,
  'ScrewCompressor' => PidKind.screwCompressor,
  _ => null
};

typedef DexpiDocumentData = ({List<DexpiPipe> pipes, List<DexpiEquipment> equipment});

DexpiDocumentData readDexpiData((Uint8List, String) input) {
  return _equipmentData(_root(input.$1), input.$2);
}

List<PidDimension> _equipmentDimensions(XmlElement owner) {
  final rows=<PidDimension>[];
  for(final e in [owner,...owner.findElements('Equipment').where((e)=>
      {'Chamber','TubeBundle','ShellAndTubeHeatExchangerTubeBundle'}.contains(_class(e)))]) {
    final id=_id(e);
    if(id.isEmpty)continue;
    for(final f in _fields(e)) {
      final key=f.getAttribute('Name'),cls=_class(e);
      final measure=switch((cls,key)) {
        ('PlateHeatExchanger' || 'PlateAndShellHeatExchanger','PlateWidth')=>PidMeasure.plateWidth,
        ('PlateHeatExchanger' || 'PlateAndShellHeatExchanger','PlateHeight')=>PidMeasure.plateHeight,
        ('TubeBundle' || 'ShellAndTubeHeatExchangerTubeBundle','TubeLength')=>PidMeasure.tubeLength,
        ('Chamber','Height')=>PidMeasure.chamberHeight,
        ('Chamber','InsideDiameter')=>PidMeasure.chamberInsideDiameter,
        ('Chamber','NominalDiameter')=>PidMeasure.chamberNominalDiameter,
        ('Chamber','Length')=>PidMeasure.chamberLength,
        ('ColumnSection','Height')=>PidMeasure.sectionHeight,
        ('ColumnSection','InsideDiameter')=>PidMeasure.sectionInsideDiameter,
        ('Tank','CylinderLength')=>PidMeasure.cylinderLength,
        ('Tank' || 'ShellAndTubeHeatExchanger' || 'TubularHeatExchanger','NominalDiameter')=>PidMeasure.shellNominalDiameter,
        _=>null,
      };
      if(measure==null) continue;
      final value=double.tryParse(f.getAttribute('Value')??'');
      final unit=switch(f.getAttribute('Units')?.trim().toLowerCase()) {
        'millimetre' || 'millimeter' || 'mm'=>'mm',
        'centimetre' || 'centimeter' || 'cm'=>'cm',
        'metre' || 'meter' || 'm'=>'m',_=>null,
      };
      if(value==null || !value.isFinite || value<=0 ||unit==null)continue;
      rows.add(PidDimension(measure,value,unit,id));
    }
  }
  return rows.where((d)=>rows.where((e)=>d.measure==e.measure && d.sourceId==e.sourceId).length==1).toList();
}

DexpiDocumentData _equipmentData(XmlElement root, String filename) {
  if (root.findElements('PipingNetworkSystem').isEmpty && root.findElements('Equipment').isEmpty) {
    throw const FormatException('dexpi');
  }
  final routes = <String, Set<String>>{};
  for (final system in root.findElements('PipingNetworkSystem')) {
    final number = _field(system, 'LineNumberAssignmentClass');
    for (final seg in system.findElements('PipingNetworkSegment')) {
      final fluid = _field(seg, 'FluidCodeAssignmentClass');
      final route = number.isEmpty
          ? seg.getAttribute('ID') ?? ''
          : [if (fluid.isNotEmpty) fluid, number].join(' ');
      if (route.isEmpty) continue;
      for (final conn in seg.findElements('Connection')) {
        for (final attr in ['FromID', 'ToID']) {
          final target = conn.getAttribute(attr);
          if (target != null && target.isNotEmpty) (routes[target] ??= {}).add(route);
        }
      }
    }
  }
  final equipment = <DexpiEquipment>[];
  final allPorts = <String, int>{};
  for (final e in root.findElements('Equipment')) {
    for (final n in e.findElements('Nozzle')) {
      final id = n.getAttribute('ID') ?? '';
      allPorts[id] = (allPorts[id] ?? 0) + 1;
    }
  }
  for (final e in root.findElements('Equipment')) {
    final kind = _equipmentKind(e);
    final id = e.getAttribute('ID') ?? '', tag = _equipmentTag(e);
    if (kind == null || id.isEmpty || tag.isEmpty) continue;
    final dims=_equipmentDimensions(e);
    final ports = <PidPortReference>[];
    for (final n in e.findElements('Nozzle')) {
      final portId = n.getAttribute('ID') ?? '', label = _nozzleTag(n);
      if (portId.isEmpty || allPorts[portId] != 1 || label.isEmpty) continue;
      ports.add(PidPortReference(portId, label, _nozzleDn(n), routes[portId]?.toList() ?? []));
    }
    final uniquePorts = ports.where((p) => ports.where((n) => p.tag == n.tag).length == 1).toList();
    if (uniquePorts.isNotEmpty || dims.isNotEmpty) {
      equipment.add((
        tag: tag,
        kind: kind,
        data: PidEquipmentReference(filename, id, uniquePorts, dims)
      ));
    }
  }
  return (pipes: _pipeLabels(root), equipment: equipment);
}

Map<int, PidInfo> matchDexpiEquipment(List<PipeTrace> parts, List<DexpiEquipment> equipment) {
  final out = <int, PidInfo>{};
  String key(String s) => s.trim().toUpperCase().replaceAll(RegExp(r'\s+'), '');
  final targets = <String, List<int>>{};
  for (final (i, p) in parts.indexed) {
    if (p.info.tag.isNotEmpty &&
        (industrialFamilies.containsKey(p.info.kind) || p.info.kind == PidKind.equipment)) {
      (targets[key(p.info.tag)] ??= []).add(i);
    }
  }
  for (final e in equipment) {
    final k = key(e.tag), ids = targets[k];
    if (ids == null ||
        ids.length != 1 ||
        equipment.where((x) => key(x.tag) == k || x.data.id == e.data.id).length != 1) {
      continue;
    }
    final i = ids.single, info = parts[i].info;
    if (info.source == PidSource.edited || info.kind != e.kind) continue;
    final data = e.data.json();
    if (info.equipmentReference != null &&
        jsonEncode(info.equipmentReference!.json()) == jsonEncode(data)) {
      continue;
    }
    out[i] = PidInfo.read({...info.toJson(), 'equipmentReference': data});
  }
  return out;
}

String _printedKey(String s) => s.toUpperCase().replaceAll(RegExp(r'\s+'), '');

// Two OCR passes may disagree on one letter of the same printed identifier.
// The number and location must agree; only one complete reading may occur in
// the supplied XML. Separate labels and repeated XML labels stay unresolved.
String? _resolveOverprint(PidInfo info, List<PidNote> notes, Map<String, List<DexpiPipe>> byLabel) {
  final reference = info.evidence!;
  final alternatives = <String>{}, numbers = <String>{};
  for (final n in notes) {
    final tag = printedLineId(n.text);
    if (tag == null || !reference.contains(n.box.center)) continue;
    final overlap = reference.intersect(n.box);
    if (overlap.isEmpty ||
        overlap.width * overlap.height < reference.width * reference.height * .70 ||
        overlap.width * overlap.height < n.box.width * n.box.height * .70) {
      return null;
    }
    final suffix = RegExp(r' (\d+)$').firstMatch(tag);
    if (suffix == null) return null;
    numbers.add(suffix[1]!);
    alternatives.add(n.text);
  }
  if (numbers.length != 1 || alternatives.length < 2) return null;
  final matches = alternatives.where((text) => byLabel.containsKey(_printedKey(text))).toList();
  return matches.length == 1 ? matches.single : null;
}

/// Index the whole printed label rather than only the line number. A single
/// line number can cover segments of different bores and piping classes.
Map<int, PidInfo> matchDexpiPipes(List<PipeTrace> parts, List<DexpiPipe> rows, String filename,
    {List<PidNote> notes = const []}) {
  final byLabel = <String, List<DexpiPipe>>{};
  for (final row in rows) {
    (byLabel[_printedKey(row.label)] ??= []).add(row);
  }
  final matches = <int, PidInfo>{};
  for (final (index, part) in parts.indexed) {
    final info = part.info;
    if (info.kind != PidKind.pipe ||
        info.dnOrigin == 'conflict' ||
        info.source == PidSource.edited ||
        info.evidence == null) {
      continue;
    }
    final reading = info.routeConflict ? _resolveOverprint(info, notes, byLabel) : null;
    if ((info.routeConflict && reading == null) || (!info.routeConflict && info.tag.isEmpty)) {
      continue;
    }
    final options =
        byLabel[_printedKey(reading ?? (info.original.isEmpty ? info.tag : info.original))];
    if (options == null || options.length != 1) continue;
    final source = options.single;
    if (info.dn.isNotEmpty && info.dn != source.dn) continue;
    final previous = info.pipeReference;
    if (previous != null &&
        previous.id == source.id &&
        previous.file == filename &&
        previous.label == source.label &&
        previous.pipingClass == source.pipingClass &&
        previous.fluidCode == source.fluidCode &&
        info.dn == source.dn) {
      continue;
    }
    matches[index] = PidInfo.read({
      ...info.toJson(),
      if (reading != null) ...{
        'tag': printedLineId(reading),
        'route': printedLineId(reading),
        'original': reading,
        'routeConflict': false
      },
      'dn': source.dn,
      'dnOrigin': 'dexpi',
      'pipeReference':
          PidPipeReference(filename, source.id, source.label, source.pipingClass, source.fluidCode)
              .toJson()
    });
  }
  return matches;
}
