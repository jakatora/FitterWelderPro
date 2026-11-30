part of 'pid_dexpi.dart';

typedef _ItemPort = ({String id, int? node, String dn});
const _segmentItems = {'PipingComponent', 'PipeOffPageConnector', 'PipeConnectorSymbol'};

/// The sequence of segment items is the Proteus representation of connected
/// components. Consecutive CenterLine elements may represent a gap drawn at a
/// crossover on the same pipe. XY coordinates alone never establish a link.
class _DexpiConnections {
  final items = <String, List<PidDrawingLink>>{};
  final pipes = <XmlElement, List<PidDrawingLink>>{};
  final Map<String, XmlElement> objects;
  _DexpiConnections(this.objects);

  _ItemPort? endpoint(XmlElement? connection, String side) {
    final id = connection?.getAttribute('${side}ID');
    final owner = objects[id];
    if (owner == null || !{'Equipment', 'Nozzle', ..._segmentItems}.contains(owner.name.local)) {
      return null;
    }
    final value = connection?.getAttribute('${side}Node');
    if (value == null) return (id: id!, node: null, dn: owner.name.local=='Nozzle'?_nozzleDn(owner):'');
    final index = int.tryParse(value);
    final points = owner.findElements('ConnectionPoints').singleOrNull;
    final nodes = points?.findElements('Node').toList();
    if (index == null ||
        index < 0 ||
        nodes == null ||
        index >= nodes.length ||
        (nodes[index].getAttribute('Type') != 'process' &&
            !(owner.name.local == 'Nozzle' && identical(nodes[index],_nozzleNode(owner))))) {
      return null;
    }
    return (id: id!, node: index, dn: owner.name.local=='Nozzle'?_nozzleDn(owner):_dn(nodes[index]) ?? '');
  }

  void read(XmlElement segment, String route) {
    final id = _id(segment);
    final connections = segment.findElements('Connection').toList();
    if (connections.length > 1) return;
    final connection = connections.singleOrNull;
    final start = endpoint(connection, 'From'), end = endpoint(connection, 'To');
    // Only these decorations and metadata are transparent to piping topology.
    const metadata = {
      'Connection',
      'GenericAttributes',
      'Association',
      'PersistentID',
      'Label',
      'PipeFlowArrow',
      'PipeSlopeSymbol',
      'InsulationSymbol',
      'Presentation',
      'Text',
      'NominalDiameter',
      'Extent'
    };
    final elements = segment.childElements.where((e) => !metadata.contains(e.name.local)).toList();
    final inlineIds = elements.where((e) => _segmentItems.contains(e.name.local)).map(_id).toList();
    if (inlineIds.toSet().length != inlineIds.length) return;
    // A terminal belonging to the segment itself must be its first/last item.
    if (start != null && inlineIds.contains(start.id) && inlineIds.first != start.id ||
        end != null && inlineIds.contains(end.id) && inlineIds.last != end.id) {
      return;
    }
    _ItemPort? previous = start;
    final strokes = <XmlElement>[];
    void append(_ItemPort? next) {
      final prior = previous;
      PidDrawingLink link(_ItemPort p) => PidDrawingLink(p.id, id, route, node: p.node, dn: p.dn);
      if (prior != null && next != null && prior.id != next.id) {
        (items[prior.id] ??= []).add(link(next));
        (items[next.id] ??= []).add(link(prior));
      }
      final ends = [
        if (prior != null) link(prior),
        if (next != null && prior?.id != next.id) link(next)
      ];
      for (final stroke in strokes) {
        pipes[stroke] = ends;
      }
      strokes.clear();
      previous = next;
    }

    for (final e in elements) {
      if (e.name.local == 'CenterLine') {
        strokes.add(e);
        continue;
      }
      if (!_segmentItems.contains(e.name.local) || !identical(objects[_id(e)], e)) {
        append(null);
        continue;
      }
      final item = _id(e);
      append((id: item, node: null, dn: ''));
    }
    append(end);
  }
}
