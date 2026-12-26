part of 'pid_dexpi.dart';

/// Source-space artwork from Proteus. Shape catalogue geometry is instantiated only at a placed symbol.
typedef DexpiStroke = ({List<Offset> points, int color, double weight, bool fill, bool dashed});
typedef DexpiText = ({
  String text,
  Offset at,
  double height,
  double angle,
  Rect? frame,
  String align,
  int color
});

class DexpiSheet {
  const DexpiSheet(this.width, this.height, this.strokes, this.labels, this.layout, this.unrendered,
      this.background);
  final int width, height, unrendered, background;
  final List<DexpiStroke> strokes;
  final List<DexpiText> labels;
  final DexpiLayout layout;
}

DexpiSheet readDexpiSheet((Uint8List, String) input) {
  final root = _root(input.$1), attr = _equipmentData(root, input.$2);
  final drawing = root.findElements('Drawing').singleOrNull;
  final extent = drawing?.getElement('Extent');
  final min = _xy(extent?.getElement('Min')), max = _xy(extent?.getElement('Max'));
  if (min == null || max == null || max.dx <= min.dx || max.dy <= min.dy) {
    throw const FormatException('dexpiGeometry');
  }
  final ratio = (max.dx - min.dx) / (max.dy - min.dy);
  if (!ratio.isFinite || ratio < .025 || ratio > 40) throw const FormatException('dexpiGeometry');
  final w = ratio >= 1 ? 1024 : (1024 * ratio).round(),
      h = ratio >= 1 ? (1024 / ratio).round() : 1024;
  final sheet = _SheetProjection.from(root, w, h);
  if (sheet == null) throw const FormatException('dexpiGeometry');
  final layout = _ProjectGeometry(root, input.$2, sheet, attr).read(0);
  final art = _ProteusArt(root, sheet)..read();
  if (layout.parts.isEmpty || art.strokes.isEmpty) throw const FormatException('dexpiGeometry');
  final presentation = drawing?.getElement('Presentation');
  final rgb =
      ['R', 'G', 'B'].map((name) => double.tryParse(presentation?.getAttribute(name) ?? ''));
  final background = rgb.every((n) => n != null && n.isFinite && n >= 0 && n <= 1)
      ? art.color(presentation)
      : 0xffffffff;
  return DexpiSheet(w, h, art.strokes, art.labels, layout, art.unrendered, background);
}

class _ProteusArt {
  _ProteusArt(this.root, this.sheet);
  final XmlElement root;
  final _SheetProjection sheet;
  final strokes = <DexpiStroke>[], labels = <DexpiText>[];
  final shapes = <(String, String), List<XmlElement>>{};
  int unrendered = 0, vertices = 0;
  double get px => sheet.width / (sheet.max.dx - sheet.min.dx);
  static const primitive = {
    'PolyLine',
    'Line',
    'CenterLine',
    'Shape',
    'Circle',
    'Ellipse',
    'TrimmedCurve',
    'Text'
  };
  static const skip = {
    'PlantInformation',
    'MetaData',
    'ShapeCatalogue',
    'GenericAttributes',
    'Association',
    'PersistentID',
    'ConnectionPoints',
    'Connection',
    'Position',
    'Scale',
    'Presentation',
    'Extent',
    'TextStringFormatSpecification',
    'PlantStructureItem'
  };
  static const unsupported = {
    'BSplineCurve',
    'NURBSCurve',
    'CompositeCurve',
    'Image',
    'Surface',
    'PolyLine3D'
  };
  double number(XmlElement? e, String key, double fallback) {
    final n = double.tryParse(e?.getAttribute(key) ?? '');
    return n != null && n.isFinite ? n : fallback;
  }

  int color(XmlElement? p) {
    int channel(String n) => (number(p, n, 0).clamp(0, 1) * 255).round();
    return 0xff000000 | (channel('R') << 16) | (channel('G') << 8) | channel('B');
  }

  final _textSources = <String,XmlElement?>{};
  static final _bracketField = RegExp(r'\[([A-Za-z][A-Za-z0-9_]*)\]');

  String textValue(XmlElement text) {
    final literal=text.getAttribute('String')??'';
    if(literal.trim().isNotEmpty) return literal;
    final expression=text.getAttribute('DependantAttribute') ?? text.getAttribute('DependentAttribute') ?? '';
    final owner=_textSources[text.getAttribute('ItemID')];
    if(owner==null || expression.isEmpty || expression.length>220) return '';
    // Older exports declare the fields which should be printed at the label
    // coordinate. Resolve only complete field expressions without evaluating code.
    final fields=_bracketField.allMatches(expression).toList();
    if(fields.isEmpty || fields.map((m)=>m[0]).join()!=expression) return '';
    final buffer=StringBuffer();
    for(final f in fields){
      final name=f[1]!;
      final values={
        if((owner.getAttribute(name)??'').trim().isNotEmpty) owner.getAttribute(name)!.trim(),
        for(final group in owner.findElements('GenericAttributes'))
          for(final field in group.findElements('GenericAttribute'))
            if(field.getAttribute('Name')==name && (field.getAttribute('Value')??'').trim().isNotEmpty)
              field.getAttribute('Value')!.trim()
      };
      if(values.length!=1) return '';
      buffer.write(values.single);
    }
    return buffer.toString();
  }

  void read() {
    final needed=root.findAllElements('Text').where((e)=>(e.getAttribute('String')??'').trim().isEmpty)
        .map((e)=>e.getAttribute('ItemID')).nonNulls.toSet();
    if(needed.isNotEmpty){
      for(final e in root.descendantElements){
        final id=e.getAttribute('ID');
        if(id!=null && needed.contains(id)) _textSources[id]=_textSources.containsKey(id)?null:e;
      }
    }
    for (final cat in root.findElements('ShapeCatalogue')) {
      for (final e in cat.childElements) {
        final key = e.getAttribute('ComponentName');
        if (key != null && key.isNotEmpty) (shapes[(e.name.local, key)] ??= []).add(e);
      }
    }
    for (final child in root.childElements) {
      walk(child);
    }
  }

  // Some Proteus labels include their own closed border alongside their text.
  // Limit text only inside that explicit rectangle, never from nearby piping.
  Rect? labelFrame(XmlElement label) {
    final border = label.findElements('PolyLine').singleOrNull;
    if (border == null) return null;
    final points = border.findElements('Coordinate').take(6).map(_xy).toList();
    if (points.length != 5 || points.any((p) => p == null) ||
        points.first != points.last) {
      return null;
    }
    final corners = points.take(4).cast<Offset>().toList();
    if (corners.toSet().length != 4) return null;
    for (var i = 0; i < 4; i++) {
      final a = corners[i], b = corners[(i + 1) % 4];
      if (a.dx != b.dx && a.dy != b.dy) return null;
    }
    return Rect.fromPoints(sheet.pixel(corners[0]), sheet.pixel(corners[2]));
  }

  void walk(XmlElement e, {Rect? frame}) {
    final tag = e.name.local;
    if (skip.contains(tag)) return;
    if (unsupported.contains(tag)) {
      unrendered++;
      return;
    }
    if (primitive.contains(tag)) {
      draw(e, (v) => v, 1, frame: frame);
      return;
    }
    final key = e.getAttribute('ComponentName'), c = _position(e);
    if (key != null && c != null) {
      // Some Proteus exports instantiate a catalogue symbol in a Label.
      // Only resolve across element types when the name has one definition.
      final defs = shapes[(tag, key)] ??
          (tag == 'Label'
              ? shapes.entries.where((e) => e.key.$2 == key).expand((e) => e.value).toList()
              : null);
      if (defs?.length == 1) {
        final d = _direction(e), scale = e.getElement('Scale');
        final sx = number(scale, 'X', 1), sy = number(scale, 'Y', 1);
        Offset map(Offset v) => c + d * (v.dx * sx) + Offset(-d.dy, d.dx) * (v.dy * sy);
        for (final source
            in defs!.single.childElements.where((n) => primitive.contains(n.name.local))) {
          draw(source, map, math.min(sx.abs(), sy.abs()));
        }
      } else {
        unrendered++;
      }
    }
    final border = tag == 'Label' ? labelFrame(e) : null;
    for (final n in e.childElements) {
      walk(n, frame: border);
    }
  }

  void draw(XmlElement e, Offset Function(Offset) map, double scale, {Rect? frame}) {
    final tag = e.name.local;
    final basis =
        tag == 'TrimmedCurve' ? (e.getElement('Circle') ?? e.getElement('Ellipse')) : null;
    final p = e.getElement('Presentation') ?? basis?.getElement('Presentation');
    final tone = color(p);
    if (tag == 'Text') {
      final value = textValue(e), position = _position(e);
      if (value.isEmpty || position == null) return;
      final h = number(e, 'Height', 2.5 * sheet.unit) * px * scale;
      final pos = sheet.pixel(map(position));
      if (h <= 0 ||
          h > sheet.height * .5 ||
          !(Rect.fromLTWH(-3, -3, sheet.width + 6, sheet.height + 6).contains(pos))) {
        return;
      }
      final d = _direction(e);
      final angle = math.atan2(d.dy, d.dx) + number(e, 'TextAngle', 0) * math.pi / 180;
      labels.add((
        text: value,
        at: pos,
        height: h,
        angle: -angle,
        frame: frame,
        align: e.getAttribute('Justification') ?? 'LeftBottom',
        color: tone
      ));
      if (labels.length > 20000) throw const FormatException('dexpiGeometry');
      return;
    }
    final values = <Offset>[];
    if (tag == 'Circle' || tag == 'Ellipse' || tag == 'TrimmedCurve') {
      final curve = tag == 'TrimmedCurve' ? (e.getElement('Circle') ?? e.getElement('Ellipse')) : e;
      if (curve == null) {
        unrendered++;
        return;
      }
      final center = _position(curve);
      if (center == null) {
        unrendered++;
        return;
      }
      final rx = number(curve, 'Radius', number(curve, 'PrimaryAxis', 0) / 2),
          ry = number(curve, 'Radius', number(curve, 'SecondaryAxis', 0) / 2);
      if (rx <= 0 || ry <= 0) {
        unrendered++;
        return;
      }
      final start = number(e, 'StartAngle', 0), end = number(e, 'EndAngle', 360);
      final raw = end - start, sweep = raw.abs() >= 359.999 ? 360.0 : raw % 360;
      final steps = (sweep / 5).ceil().clamp(1, 72), dir = _direction(curve);
      for (var i = 0; i <= steps; i++) {
        final a = (start + sweep * i / steps) * math.pi / 180;
        values
            .add(center + dir * (rx * math.cos(a)) + Offset(-dir.dy, dir.dx) * (ry * math.sin(a)));
      }
    } else {
      for (final coord in e.findElements('Coordinate')) {
        final v = _xy(coord);
        if (v == null) {
          unrendered++;
          return;
        }
        values.add(v);
      }
    }
    if (values.length < 2) return;
    vertices += values.length;
    if (vertices > 450000 || strokes.length > 80000) throw const FormatException('dexpiGeometry');
    final points = values.map((p) => sheet.pixel(map(p))).toList();
    if (points.any((p) => !p.dx.isFinite || !p.dy.isFinite || p.distance > 1e7)) {
      unrendered++;
      return;
    }
    final filled = e.getAttribute('Filled') == 'Solid';
    if (tag == 'Shape' && !filled && points.first != points.last) points.add(points.first);
    final specified=number(p,'LineWeight',0);
    final weight=specified>0 ? specified*px*scale : .6;
    strokes.add((
      points: points,
      color: tone,
      weight: weight.clamp(.45, 7.0),
      fill: filled,
      dashed: (p?.getAttribute('LineType') ?? '0') == '2'
    ));
  }
}
