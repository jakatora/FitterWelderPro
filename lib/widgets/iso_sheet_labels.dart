import 'package:flutter/material.dart';
import '../i18n/app_language.dart';

/// Position is tied to a particular occurrence on this sheet, never to
/// the value alone. Equal lengths are independently editable.
const List<Color> isoSegmentPalette = [
  Color(0xff1565c0),
  Color(0xff00796b),
  Color(0xffd84315),
  Color(0xff6a1b9a),
  Color(0xffc62828),
  Color(0xff2e7d32),
  Color(0xff283593),
  Color(0xff5d4037),
];

Color isoSegmentColor(int sequenceNumber) =>
    isoSegmentPalette[(sequenceNumber - 1).abs() % isoSegmentPalette.length];

class IsoSheetComponentMarker {
  const IsoSheetComponentMarker({
    required this.at,
    required this.color,
    this.diamond = false,
    this.label,
    this.key,
    this.onTap,
  });
  final Offset at;
  final Color color;
  final bool diamond;
  final String? label;
  final Key? key;
  final VoidCallback? onTap;
}

class IsoSheetPin {
  const IsoSheetPin(this.key, this.number, this.label, this.at, this.open,
      {this.uncertain = false,
      this.checked = false,
      this.active = false,
      this.color,
      this.pipe});
  final Key key;
  final int number;
  final String label;
  final Offset at;
  final VoidCallback open;
  final bool uncertain, checked, active;
  final Color? color;
  final ({Offset a, Offset b})? pipe;
}

class IsoSheetLabels extends StatelessWidget {
  const IsoSheetLabels(
      {super.key,
      required this.photoSize,
      required this.pins,
      this.avoid = const [],
      this.componentsOnly = false,
      this.components = const []});
  final bool componentsOnly;
  final Size photoSize;
  final List<IsoSheetPin> pins;
  final List<Rect> avoid;
  final List<IsoSheetComponentMarker> components;

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (context, box) {
        final size = box.biggest;
        if (size.isEmpty || !size.isFinite || photoSize.isEmpty) {
          return const SizedBox.shrink();
        }
        final photo = Alignment.center.inscribe(
            applyBoxFit(BoxFit.contain, photoSize, size).destination,
            Offset.zero & size);
        Offset point(Offset p) =>
            photo.topLeft + Offset(p.dx * photo.width, p.dy * photo.height);
        // Component lengths need the same collision checks, leader lines and
        // touch targets as pipe dimensions. Keep both tied to the source point.
        final bodies = <IsoSheetPin, IsoSheetComponentMarker>{};
        for (final (i, c) in components.indexed) {
          if (c.label == null || c.label!.isEmpty || !c.at.isFinite) continue;
          final pin = IsoSheetPin(c.key ?? ValueKey(('component', i)), i + 1,
              c.label!, c.at, () => c.onTap?.call(), color: c.color);
          bodies[pin] = c;
        }
        final pins = [
          if (!componentsOnly) ...this.pins,
          ...bodies.keys,
        ];
        final placed = <({IsoSheetPin pin, Rect area, bool compact})>[];
        final occupied = <Rect>[
          for (final rect in avoid)
            Rect.fromPoints(point(rect.topLeft), point(rect.bottomRight)),
          for (final pin in pins)
            Rect.fromCircle(center: point(pin.at), radius: 4),
        ];
        // Keep a full touch target. If the drawing is crowded, retain the
        // number and its accessible value. All rows remain available below.
        final dense = (pins.length >= 6 || bodies.isNotEmpty) && pins.length <= 18;
        bool crosses(Offset a, Offset b, Offset c, Offset d) {
          double side(Offset p, Offset q, Offset x) =>
              (q.dx - p.dx) * (x.dy - p.dy) - (q.dy - p.dy) * (x.dx - p.dx);
          return side(a, b, c) * side(a, b, d) < 0 &&
              side(c, d, a) * side(c, d, b) < 0;
        }

        final anchors = {for (final pin in pins) pin: point(pin.at)};
        bool passesNear(Offset a, Offset b, Offset c) {
          final d = b - a, p = c - a;
          final t = d.dx * p.dx + d.dy * p.dy;
          return t > 0 &&
              t < d.distanceSquared &&
              (d.dx * p.dy - d.dy * p.dx).abs() < 6 * d.distance;
        }

        bool overlapsLeader(Offset from, Offset to, Rect area) {
          for (int step = 1; step <= 10; step++) {
            if (area.contains(Offset.lerp(from, to, step / 10)!)) {
              return true;
            }
          }
          return false;
        }

        double arrange(Iterable<IsoSheetPin> order,
            {bool reset = true, Rect? previous}) {
          if (reset) placed.clear();
          var score = 0.0;
          for (final pin in order) {
            final anchor = point(pin.at);
            if (!pin.at.isFinite || !photo.inflate(1).contains(anchor)) {
              continue;
            }

            for (final compact in [false, true]) {
              final w = compact
                  ? 44.0
                  : (35.0 + pin.label.length * 7.1).clamp(
                      64.0,
                      dense && size.width < 310 && pin.label.length <= 7
                          ? (pins.length > 10 ? 70.0 : 76.0)
                          : 126.0);
              if (size.width < w || size.height < 44) continue;
              Rect? slot;
              double best = double.infinity;
              for (final dy in [
                -28.0,
                28.0,
                0.0,
                -54.0,
                54.0,
                -78.0,
                78.0,
                -100.0,
                100.0,
                if (dense) ...[
                  if (pins.length > 10) ...[-44.0, 44.0],
                  -126.0,
                  126.0,
                  if (previous != null) previous.center.dy - anchor.dy,
                  -148.0,
                  148.0,
                  for (var y = 22.0; y <= size.height - 22; y += 44)
                    y - anchor.dy,
                  size.height - 22 - anchor.dy
                ],
              ]) {
                for (final dx in [
                  0.0,
                  w * .5 + 9,
                  -w * .5 - 9,
                  w + 8,
                  -w - 8,
                  if (dense) ...[
                    if (previous != null) previous.center.dx - anchor.dx,
                    size.width / 2 - anchor.dx,
                    if (pins.length > 10) ...[
                      w * .25,
                      -w * .25,
                      w * 1.5,
                      -w * 1.5
                    ],
                    w * .5,
                    -w * .5,
                    w / 2 - anchor.dx,
                    size.width - w / 2 - anchor.dx
                  ]
                ]) {
                  // A pin near a paper edge may still have space against
                  // the frame. Keep the whole button inside the hit area.
                  var center = anchor + Offset(dx, dy);
                  if (dense) {
                    center = Offset(
                        center.dx.clamp(w / 2, size.width - w / 2).toDouble(),
                        center.dy.clamp(22.0, size.height - 22).toDouble());
                  }
                  final r =
                      Rect.fromCenter(center: center, width: w, height: 44);
                  if (r.left < 0 ||
                      r.top < 0 ||
                      r.bottom > size.height ||
                      r.right > size.width ||
                      placed.any((p) => p.area.overlaps(r)) ||
                      occupied.any(r.deflate(6).overlaps)) {
                    continue;
                  }
                  final length = (r.center - anchor).distance;
                  if (length >= best) continue;
                  final crossing = dense &&
                      placed.any((p) => crosses(
                          anchor, r.center, point(p.pin.at), p.area.center));
                  final blocks = placed.any((p) =>
                      overlapsLeader(anchor, r.center, p.area.deflate(5)) ||
                      overlapsLeader(
                          point(p.pin.at), p.area.center, r.deflate(5)));
                  final through = dense &&
                      anchors.values.any((p) =>
                          p != anchor && passesNear(anchor, r.center, p));
                  final cost = length +
                      (dense && length > 108 ? (length - 108) * 3.0 : 0.0) +
                      (blocks ? 850 : 0) +
                      (through ? 450 : 0) +
                      (crossing ? 1050 : 0);
                  if (cost < best) {
                    best = cost;
                    slot = r;
                  }
                }
              }
              if (slot != null) {
                score += best + (compact ? 1000 : 0);
                placed.add((pin: pin, area: slot, compact: compact));
                break;
              }
            }
          }

          return score + (pins.length - placed.length) * 100000;
        }

        var best = arrange(pins);
        // Try reserving the tightest edge positions first. Keep photo
        // numbering and accessibility traversal independent of packing.
        if (dense && best > pins.length * 52) {
          var winner = placed.toList();
          for (final order in [
            [...pins]..sort(
                (a, b) => (b.at.dy - .5).abs().compareTo((a.at.dy - .5).abs())),
            [...pins]..sort(
                (a, b) => (a.at.dy - .5).abs().compareTo((b.at.dy - .5).abs())),
            [...pins]..sort((a, b) =>
                (a.at.dx + a.at.dy * .5).compareTo(b.at.dx + b.at.dy * .5)),
            if (pins.length > 10)
              [...pins]..sort((a, b) =>
                  (a.at.dx - a.at.dy * .5).compareTo(b.at.dx - b.at.dy * .5)),
            if (pins.length > 10)
              [...pins]..sort(
                  (a, b) => (a.at.dx - a.at.dy).compareTo(b.at.dx - b.at.dy)),
            pins.reversed,
            [...pins]..sort((a, b) => a.at.dx.compareTo(b.at.dx)),
            [...pins]..sort((a, b) => b.at.dx.compareTo(a.at.dx)),
            [...pins]..sort((a, b) => a.at.dy.compareTo(b.at.dy)),
            [...pins]..sort((a, b) => b.at.dy.compareTo(a.at.dy)),
          ]) {
            final score = arrange(order);
            if (score < best) {
              best = score;
              winner = placed.toList();
            }
          }
          placed
            ..clear()
            ..addAll(winner)
            ..sort((a, b) => a.pin.number.compareTo(b.pin.number));
        }
        // With the rest of the sheet fixed, revisit each crowded label.
        // This frees positions that the first pass may have blocked.
        if (dense && best >= 450 && placed.length == pins.length) {
          for (final p in placed.toList()) {
            placed.remove(p);
            arrange([p.pin], reset: false, previous: p.area);
            if (placed.length < pins.length) placed.add(p);
          }
          placed.sort((a, b) => a.pin.number.compareTo(b.pin.number));
        }
        final colors = Theme.of(context).colorScheme;
        Widget badge(IsoSheetPin p, bool compact) {
          final bg = p.uncertain ? Colors.amber.shade200 : (p.color ?? colors.primary);
          final ink = p.uncertain ? Colors.black : (p.color != null ? Colors.white : colors.onPrimary);
          final title =
              context.tr(pl: 'Wymiar ${p.number}', en: 'Dimension ${p.number}');
          return Semantics(
              button: true,
              excludeSemantics: true,
              label: '$title, ${p.label}',
              onTap: p.open,
              child: GestureDetector(
                  key: p.key,
                  behavior: HitTestBehavior.opaque,
                  onTap: p.open,
                  child: Center(
                      child: Container(
                    height: p.active ? 31 : 27,
                    margin: const EdgeInsets.symmetric(horizontal: 2),
                    decoration: BoxDecoration(
                        color: bg,
                        borderRadius: BorderRadius.circular(9),
                        border: Border.all(
                            color: p.active
                                ? const Color(0xffffd54f)
                                : Colors.white,
                            width: p.active ? 2.8 : 1.5),
                        boxShadow: p.active
                            ? const [
                                BoxShadow(
                                    color: Color(0xddffab00),
                                    blurRadius: 8,
                                    spreadRadius: 2),
                                BoxShadow(
                                    color: Colors.black38,
                                    blurRadius: 4,
                                    offset: Offset(0, 1)),
                              ]
                            : const [
                                BoxShadow(
                                    color: Colors.black26,
                                    blurRadius: 3,
                                    offset: Offset(0, 1)),
                              ]),
                    padding: const EdgeInsets.symmetric(horizontal: 5),
                    child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Row(mainAxisSize: MainAxisSize.min, children: [
                          if (p.checked)
                            Icon(Icons.check, size: 13, color: ink),
                          Text('${p.number}',
                              style: TextStyle(
                                  color: ink,
                                  fontSize: 12,
                                  fontWeight: FontWeight.w700)),
                          if (!compact) ...[
                            Container(
                                width: 1,
                                height: 13,
                                color: ink.withValues(alpha: .5),
                                margin:
                                    const EdgeInsets.symmetric(horizontal: 4)),
                            Text(p.label,
                                style: TextStyle(
                                    color: ink,
                                    fontSize: 14,
                                    fontWeight: FontWeight.bold)),
                          ]
                        ])),
                  ))));
        }

        // At the edge of a crowded sheet a pin may have no unobstructed
        // straight path to its number. Route around the blocking badge.
        Offset? bend(IsoSheetPin pin, Rect area) {
          if (!dense) return null;
          final a = anchors[pin]!, b = area.center;
          final obstacles = [
            for (final p in placed)
              if (p.pin != pin)
                Rect.fromCenter(
                    center: p.area.center, width: p.area.width, height: 32)
          ];
          final blocked = obstacles.where((r) => overlapsLeader(a, b, r));
          if (blocked.isEmpty) return null;
          bool clear(Offset x, Offset y) =>
              !obstacles.any((r) => overlapsLeader(x, y, r)) &&
              !anchors.values.any((v) => v != a && passesNear(x, y, v)) &&
              !placed.any((p) =>
                  p.pin != pin &&
                  crosses(x, y, anchors[p.pin]!, p.area.center));
          Offset? best;
          var distance = double.infinity;
          for (final box in blocked) {
            for (final r in [box.inflate(5), box.inflate(10)]) {
              for (final v in [
                r.topLeft,
                r.topRight,
                r.bottomLeft,
                r.bottomRight
              ]) {
                if (!(Offset.zero & size).contains(v) ||
                    !clear(a, v) ||
                    !clear(v, b)) {
                  continue;
                }
                final length = (a - v).distance + (v - b).distance;
                if (length < distance) {
                  distance = length;
                  best = v;
                }
              }
            }
          }
          return best;
        }

        final pipeHighlights = [
          for (final pin in this.pins)
            if (pin.pipe case final seg?)
              (
                a: point(seg.a),
                b: point(seg.b),
                color: pin.color ?? const Color(0xff1558bb),
                active: pin.active,
              )
        ];
        final componentDots = [
          for (final c in components)
            if (c.at.isFinite)
              (at: point(c.at), color: c.color, diamond: c.diamond)
        ];
        final componentPills = [
          for (final p in placed)
            if (bodies[p.pin] case final marker?)
              (marker: marker, area: p.area),
        ];
        return Stack(children: [
          if (pipeHighlights.isNotEmpty || componentDots.isNotEmpty)
            Positioned.fill(
                child: IgnorePointer(
                    child: CustomPaint(
                        key: const Key('iso-route-overlay'),
                        painter: _RouteOverlayPainter(pipeHighlights, componentDots)))),
          for (final p in placed)
            Positioned.fill(
                child: IgnorePointer(
                    child: CustomPaint(
                        painter: _PipeNumberLeader(point(p.pin.at),
                            p.area.center, bend(p.pin, p.area),
                            color: p.pin.color ?? const Color(0xff1558bb))))),
          for (final cp in componentPills)
            Positioned.fromRect(
                rect: cp.area,
                child: GestureDetector(
                    key: cp.marker.key,
                    onTap: cp.marker.onTap,
                    behavior: HitTestBehavior.opaque,
                    child: Center(child: Container(
                        height: 28,
                        margin: const EdgeInsets.symmetric(horizontal: 2),
                        decoration: BoxDecoration(
                            color: Colors.white.withValues(alpha: .94),
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(color: cp.marker.color, width: 1.6),
                            boxShadow: const [
                              BoxShadow(
                                  color: Colors.black26,
                                  blurRadius: 2,
                                  offset: Offset(0, 1))
                            ]),
                        child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 6),
                            child: FittedBox(
                                fit: BoxFit.scaleDown,
                                child: Row(mainAxisSize: MainAxisSize.min, children: [
                                  Icon(
                                      cp.marker.diamond
                                          ? Icons.change_history
                                          : Icons.trip_origin,
                                      size: 11,
                                      color: cp.marker.color),
                                  const SizedBox(width: 3),
                                  Text(cp.marker.label!,
                                      style: TextStyle(
                                          color: Color.alphaBlend(
                                              Colors.black26, cp.marker.color),
                                          fontSize: 12,
                                          fontWeight: FontWeight.w800)),
                                ]))))))),
          for (final p in placed)
            if (!bodies.containsKey(p.pin))
              Positioned.fromRect(rect: p.area, child: badge(p.pin, p.compact)),
        ]);
      });
}

class _RouteOverlayPainter extends CustomPainter {
  const _RouteOverlayPainter(this.segments, this.components);
  final List<({Offset a, Offset b, Color color, bool active})> segments;
  final List<({Offset at, Color color, bool diamond})> components;

  @override
  void paint(Canvas canvas, Size size) {
    final stroke = Paint()..strokeCap = StrokeCap.round;
    // Draw inactive segments first, then active segment on top with a crisp halo.
    for (final passActive in const [false, true]) {
      for (final seg in segments) {
        if (seg.active != passActive) continue;
        if (seg.active) {
          stroke
            ..color = const Color(0xffffd54f).withValues(alpha: .95)
            ..strokeWidth = 11.0;
          canvas.drawLine(seg.a, seg.b, stroke);
          stroke
            ..color = Colors.white
            ..strokeWidth = 7.0;
          canvas.drawLine(seg.a, seg.b, stroke);
          stroke
            ..color = seg.color
            ..strokeWidth = 4.2;
          canvas.drawLine(seg.a, seg.b, stroke);
          canvas.drawCircle(seg.a, 4.5, stroke);
          canvas.drawCircle(seg.b, 4.5, stroke);
        } else {
          stroke
            ..color = Colors.white.withValues(alpha: .85)
            ..strokeWidth = 6.0;
          canvas.drawLine(seg.a, seg.b, stroke);
          stroke
            ..color = seg.color.withValues(alpha: .88)
            ..strokeWidth = 3.4;
          canvas.drawLine(seg.a, seg.b, stroke);
          canvas.drawCircle(seg.a, 3.0, stroke);
          canvas.drawCircle(seg.b, 3.0, stroke);
        }
      }
    }
    for (final c in components) {
      final fill = Paint()..color = c.color;
      final ring = Paint()
        ..color = Colors.white
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.8;
      if (c.diamond) {
        final path = Path()
          ..moveTo(c.at.dx, c.at.dy - 6.5)
          ..lineTo(c.at.dx + 6.5, c.at.dy)
          ..lineTo(c.at.dx, c.at.dy + 6.5)
          ..lineTo(c.at.dx - 6.5, c.at.dy)
          ..close();
        canvas.drawPath(path, fill);
        canvas.drawPath(path, ring);
      } else {
        canvas.drawCircle(c.at, 5.5, fill);
        canvas.drawCircle(c.at, 5.5, ring);
      }
    }
  }

  @override
  bool shouldRepaint(_RouteOverlayPainter old) {
    if (old.segments.length != segments.length ||
        old.components.length != components.length) {
      return true;
    }
    for (var i = 0; i < segments.length; i++) {
      if (old.segments[i] != segments[i]) return true;
    }
    for (var i = 0; i < components.length; i++) {
      if (old.components[i] != components[i]) return true;
    }
    return false;
  }
}

class _PipeNumberLeader extends CustomPainter {
  const _PipeNumberLeader(this.start, this.end, this.bend,
      {this.color = const Color(0xff1558bb)});
  final Offset? bend;
  final Offset start, end;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final stroke = Paint()..strokeCap = StrokeCap.round;
    for (final outline in [true, false]) {
      stroke.color = outline ? Colors.white : color;
      stroke.strokeWidth = outline ? 3 : 1.5;
      canvas.drawLine(start, bend ?? end, stroke);
      if (bend != null) canvas.drawLine(bend!, end, stroke);
      canvas.drawCircle(start, outline ? 3.5 : 2.5, stroke);
    }
  }

  @override
  bool shouldRepaint(_PipeNumberLeader old) =>
      old.start != start || old.end != end || old.bend != bend || old.color != color;
}
