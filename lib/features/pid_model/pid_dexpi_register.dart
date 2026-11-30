part of 'pid_dexpi.dart';

(PidKind, ValveType) _inlineClass(XmlElement c, bool diaphragm) {
  final type = switch (_class(c)) {
    'OperatedValve' when diaphragm => ValveType.diaphragm,
    'GlobeValve' => ValveType.globe,
    'BallValve' => ValveType.ball,
    'PlugValve' => ValveType.plug,
    'GateValve' => ValveType.gate,
    'ButterflyValve' => ValveType.butterfly,
    'SwingCheckValve' || 'CheckValve' => ValveType.check,
    'SpringLoadedGlobeSafetyValve' || 'SpringLoadedAngleGlobeSafetyValve' => ValveType.safety,
    _ => ValveType.unknown
  };
  final kind = switch (_class(c)) {
    'BlindFlange' => PidKind.blindFlange,
    'Flange' => PidKind.flange,
    'RestrictionOrifice' => PidKind.restrictionOrifice,
    'PipeFitting' when c.getAttribute('ComponentName') == 'PLUG_SHAPE' => PidKind.plug,
    'PipeReducer' || 'Reducer' => PidKind.reducer,
    'PipeTee' => PidKind.tee,
    'OPC' when c.name.local == 'PipeConnectorSymbol' => PidKind.offPage,
    'FlowInPipeOffPageConnector' ||
    'FlowOutPipeOffPageConnector' ||
    'FlowInPipeConnectorSymbol' ||
    'FlowOutPipeConnectorSymbol' =>
      PidKind.offPage,
    'OperatedValve' || 'ShutOffValve' || 'TightShutOffValve' => PidKind.valve,
    _ => type == ValveType.unknown ? PidKind.drawingMark : PidKind.valve
  };
  return (kind, type);
}

enum DexpiGroup { equipment, port, line, inline, instrument }

class DexpiRegisterItem {
  const DexpiRegisterItem(this.id, this.group, this.info, this.ownerId);
  final String id;
  final DexpiGroup group;
  final PidInfo info;
  final String? ownerId;
  String get title => info.tag.isEmpty ? id : info.tag;
  String name(bool pl) {
    final type = info.drawingReference!.type;
    return switch (type) {
      'CentrifugalPump' => pl ? 'Pompa odśrodkowa' : 'Centrifugal pump',
      'Impeller' => pl ? 'Wirnik' : 'Impeller',
      'Displacer' => pl ? 'Wypornik' : 'Displacer',
      'Chamber' => pl ? 'Komora' : 'Chamber',
      'TubeBundle' => pl ? 'Wiązka rur' : 'Tube bundle',
      'PipingNetworkSegment' => pl ? 'Odcinek rurociągu' : 'Pipe segment',
      _ => info.noun(pl),
    };
  }
}

class DexpiRegister {
  DexpiRegister(this.items, this.omitted, {this.drawingNames=const {}});
  final Set<String> drawingNames;
  final Map<String, DexpiRegisterItem> items;
  final int omitted;
  late final children = _children();
  Map<String, List<DexpiRegisterItem>> _children() {
    final result = <String, List<DexpiRegisterItem>>{};
    for (final item in items.values) {
      final parent = item.ownerId;
      if (parent != null) (result[parent] ??= []).add(item);
    }
    return result;
  }
}

/// Read the engineering register independently of the drawing projection. There
/// is no synthetic position for an unplaced item.
DexpiRegister readDexpiRegister((Uint8List, String) input) {
  final root = _root(input.$1);
  final selected = <(XmlElement, DexpiGroup, XmlElement?)>[];
  void equipment(XmlElement e, XmlElement? parent) {
    selected.add((e, DexpiGroup.equipment, parent));
    for (final n in e.findElements('Nozzle')) {
      selected.add((n, DexpiGroup.port, e));
    }
    for (final sub in e.findElements('Equipment')) {
      equipment(sub, e);
    }
  }

  for (final e in root.findElements('Equipment')) {
    equipment(e, null);
  }
  for (final system in root.findElements('PipingNetworkSystem')) {
    for (final seg in system.findElements('PipingNetworkSegment')) {
      selected.add((seg, DexpiGroup.line, system));
      for (final child in seg.childElements.where((e) => _segmentItems.contains(e.name.local))) {
        selected.add((child, DexpiGroup.inline, seg));
      }
    }
  }
  for (final i in root.findElements('ProcessInstrumentationFunction')) {
    selected.add((i, DexpiGroup.instrument, null));
  }
  final counts = <String, int>{};
  for (final (e, _, _) in selected) {
    counts[_id(e)] = (counts[_id(e)] ?? 0) + 1;
  }
  final objects = {
    for (final (e, _, _) in selected)
      if (_id(e).isNotEmpty && counts[_id(e)] == 1) _id(e): e
  };
  final connections = _DexpiConnections(objects), routes = <String, String>{};
  for (final (seg, group, system) in selected) {
    if (group != DexpiGroup.line || !identical(objects[_id(seg)], seg)) continue;
    final number = _field(system!, 'LineNumberAssignmentClass');
    final medium = _field(seg, 'FluidCodeAssignmentClass');
    final tag = number.isEmpty
        ? seg.getAttribute('TagName')?.trim() ?? ''
        : [if (medium.isNotEmpty) medium, number].join(' ');
    routes[_id(seg)] = tag.isEmpty ? _id(seg) : tag;
    connections.read(seg, routes[_id(seg)]!);
  }
  final entries = <String, DexpiRegisterItem>{};
  for (final (e, group, parent) in selected) {
    final id = _id(e);
    if (!identical(objects[id], e)) continue;
    final cls = _class(e);
    if (cls == 'Equipment' && _equipmentTag(e).isEmpty && e.findElements('Nozzle').isEmpty) {
      continue;
    }
    final portValues = [for (final n in _nodes(e)) _dn(n) ?? ''];
    final nodeValues = portValues.toSet();
    // Vessel and chamber diameters describe the body. The nozzle owns the pipe DN.
    final dn = group == DexpiGroup.equipment ? '' : group == DexpiGroup.port ? _nozzleDn(e) : group==DexpiGroup.inline ? _inlineDn(e) : _dn(e) ?? (nodeValues.length == 1 ? nodeValues.single : '');
    final tag = switch (group) {
      DexpiGroup.equipment => _equipmentTag(e),
      DexpiGroup.port => _nozzleTag(e),
      DexpiGroup.line => routes[id]!,
      DexpiGroup.inline => _inlineTag(e),
      DexpiGroup.instrument => _labelText(e).isNotEmpty
          ? _labelText(e).join(' ')
          : [
              e.getAttribute('TagName')?.trim() ?? '',
              _field(e, 'ProcessInstrumentationFunctionNumberAssignmentClass')
            ].where((s) => s.isNotEmpty).join(' ')
    };
    final (kind, type) = switch (group) {
      DexpiGroup.equipment => (_equipmentKind(e) ?? PidKind.equipment, ValveType.unknown),
      DexpiGroup.port => (PidKind.nozzle, ValveType.unknown),
      DexpiGroup.line => (PidKind.pipe, ValveType.unknown),
      DexpiGroup.instrument => (PidKind.instrument, ValveType.unknown),
      DexpiGroup.inline => _inlineClass(
          e,
          cls == 'OperatedValve' &&
              {'DIAPHRAGM_VALVE', 'DIAPHRAGM_VALVE_SHAPE', 'MEMBRANVENTIL'}
                  .contains(e.getAttribute('ComponentName')?.trim().toUpperCase()))
    };
    final owner = parent == null ? null : _id(parent);
    final conn = group == DexpiGroup.line ? e.findElements('Connection').singleOrNull : null;
    final ends = [
      for (final side in ['From', 'To'])
        if (connections.endpoint(conn, side) case final end?)
          PidDrawingLink(end.id, id, routes[id]!, node: end.node, dn: end.dn)
    ];
    final dimensions=group==DexpiGroup.equipment?_equipmentDimensions(e):const <PidDimension>[];
    final info = PidInfo(
        kind: kind,
        tag: tag,
        dn: dn,
        dnOrigin: dn.isEmpty ? '' : 'dexpi',
        source: PidSource.engineering,
        valveType: type,
        equipmentReference:dimensions.isEmpty?null:PidEquipmentReference(input.$2,id,[],dimensions),
        drawingReference: PidDrawingReference(input.$2, id, cls,
            continuation: _continuation(e),
            portSizes: portValues,
            sizeCodes: [
              if (group == DexpiGroup.line) _sizeCode(e),
              for (final n in _nodes(e)) _sizeCode(n)
            ],
            links: group == DexpiGroup.line ? ends : connections.items[id] ?? const []));
    entries[id] = DexpiRegisterItem(id, group, info, objects.containsKey(owner) ? owner : null);
  }
  if (entries.isEmpty) throw const FormatException('dexpi');
  return DexpiRegister(entries, selected.length - entries.length, drawingNames:_drawingNumbers(root));
}
