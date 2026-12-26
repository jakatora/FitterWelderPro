part of 'pid_dexpi.dart';

String _attribute(XmlElement? e, String name) =>
    e?.getAttribute(name)?.trim() ?? '';

Set<String> _drawingNumbers(XmlElement root) {
  final drawing = root.findElements('Drawing').singleOrNull;
  if (drawing == null) return {};
  final numbers = <String>{
    ..._values(drawing, 'DrawingNumberAssignmentClass'),
    for (final group in drawing.findElements('GenericAttributes'))
      for (final f in group.findElements('GenericAttribute'))
        if ({'DrawingNumber', 'Drawing_Number', 'DrawingNumber_Sheet'}
            .contains(_attribute(f, 'Name')))
          _attribute(f, 'Value')
  }..remove('');
  if (numbers.isNotEmpty) return numbers.length == 1 ? numbers : {};
  final name = _attribute(drawing, 'Name');
  return {if (name.isNotEmpty) name};
}

PidContinuation? _continuation(XmlElement e) {
  if (!{'PipeOffPageConnector', 'PipeConnectorSymbol'}.contains(e.name.local)) {
    return null;
  }
  final direction = switch (_class(e)) {
    'FlowInPipeOffPageConnector' || 'FlowInPipeConnectorSymbol' => 'in',
    'FlowOutPipeOffPageConnector' || 'FlowOutPipeConnectorSymbol' => 'out',
    _ => '',
  };
  final numbers = <String>{
    ..._values(e, 'PipeConnectorNumberAssignmentClass'),
    for (final g in e
        .findElements('GenericAttributes')
        .where((g) => _attribute(g, 'Set') == 'DexpiCustomAttributes'))
      for (final f in g.findElements('GenericAttribute'))
        if (_attribute(f, 'Name') == 'PipeOffPageConnectorNumber')
          _attribute(f, 'Value')
  }..remove('');
  final refs = e.childElements.where((v) => {
        'PipeOffPageConnectorReference',
        'CrossPageConnection'
      }.contains(v.name.local));
  final ref = refs.singleOrNull,
      own = e.findElements('PersistentID').singleOrNull;
  final legacy = ref?.name.local == 'CrossPageConnection';
  final linked =
      legacy ? ref?.findElements('LinkedPersistentID').singleOrNull : null;
  final byNumber =
      ref != null && _class(ref) == 'PipeOffPageConnectorReferenceByNumber';
  final object =
      ref != null && _class(ref) == 'PipeOffPageConnectorObjectReference'
          ? ref
              .findElements('Association')
              .where((a) => _attribute(a, 'Type') == 'refers to')
              .singleOrNull
          : null;
  final conflicting = byNumber &&
      [
        'ReferencedDrawingNumberAssignmentClass',
        'ReferencedConnectorNumberAssignmentClass'
      ].any((field) => _values(ref, field).length > 1);
  return PidContinuation(
      number: numbers.singleOrNull ?? '',
      direction: direction,
      drawing: conflicting
          ? ''
          : byNumber
              ? _field(ref, 'ReferencedDrawingNumberAssignmentClass')
              : legacy
                  ? _attribute(ref, 'DrawingName')
                  : '',
      connector: conflicting
          ? ''
          : byNumber
              ? _field(ref, 'ReferencedConnectorNumberAssignmentClass')
              : legacy
                  ? _attribute(ref, 'LinkLabel')
                  : '',
      localId: _attribute(own, 'Identifier'),
      namespace: _attribute(own, 'Context'),
      targetId: _attribute(linked, 'Identifier'),
      targetNamespace: _attribute(linked, 'Context'),
      objectId: _attribute(object, 'ItemID'));
}

/// An unqualified connector number is a lead for the installer to compare.
/// Never use the XML ID across files or use a filename as a sheet number.
enum PidLinkEvidence { project, numberOnly }

Map<String, PidLinkEvidence> matchPidContinuation(
    PidDrawingReference source, DexpiRegister target,
    {required bool sameFile}) {
  final link = source.continuation;
  final result = <String, PidLinkEvidence>{};
  if (link == null || !link.hasTarget) return result;
  if (link.drawing.isNotEmpty && !target.drawingNames.contains(link.drawing)) {
    return result;
  }
  for (final item in target.items.values) {
    final end = item.info.drawingReference?.continuation;
    if (end == null || (sameFile && item.id == source.id)) continue;
    if (link.direction.isNotEmpty && end.direction == link.direction) continue;
    if (link.objectId.isNotEmpty && (!sameFile || link.objectId != item.id)) {
      continue;
    }
    if (link.targetId.isNotEmpty &&
        (link.targetNamespace.isEmpty ||
            link.targetNamespace != end.namespace ||
            link.targetId != end.localId)) {
      continue;
    }
    if (link.connector.isNotEmpty && link.connector != end.number) continue;
    if (link.objectId.isNotEmpty ||
        link.targetId.isNotEmpty ||
        (link.drawing.isNotEmpty && link.connector.isNotEmpty)) {
      result[item.id] = PidLinkEvidence.project;
    } else if (link.connector.isNotEmpty) {
      result[item.id] = PidLinkEvidence.numberOnly;
    }
  }
  return result;
}
