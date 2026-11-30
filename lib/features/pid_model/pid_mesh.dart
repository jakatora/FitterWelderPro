import 'dart:math' as math;
import 'dart:ui';
import 'pid_reader.dart';
import 'pid_info.dart';
import 'pid_catalog.dart';
import 'pid_engineering_data.dart';
import 'pid_angle_valve.dart';
import 'pid_evrb_mesh.dart';
part 'pid_industrial_mesh.dart';
part 'pid_piping_mesh.dart';
part 'pid_vfy_mesh.dart';

typedef ModelPoint = ({double x, double y, double z});
typedef TubeRing = List<ModelPoint>;
typedef MeshSolid = ({PipeTrace line, TubeRing a, TubeRing b, int material, bool capped});

/// Use one diameter scale throughout a verified sheet and its isolated views.
/// When all pipes have explicit outside diameters, use those. Otherwise a
/// complete set of nominal sizes can represent relative DN, in drawing units.
class PidBoreScale {
  const PidBoreScale._(this.maximum, this.outer);
  final double maximum;
  final bool outer;
  static const schematic = PidBoreScale._(0, false);
  static PidBoreScale from(List<PipeTrace> parts) {
    final pipes = parts.where((p) => p.info.kind == PidKind.pipe).map((p) => p.info).toList();
    if (pipes.length < 2 || pipes.any((i) => i.needsReview)) return schematic;
    bool valid(double? d) => d != null && d.isFinite && d > 0;
    final outer = pipes.every((p) => valid(p.outerDiameterMm));
    if (!outer && !pipes.every((p) => valid(double.tryParse(p.dn)))) return schematic;
    final sizes = pipes.map((p) => outer ? p.outerDiameterMm! : double.parse(p.dn)).toSet();
    return sizes.length < 2 ? schematic : PidBoreScale._(sizes.reduce(math.max), outer);
  }

  double factor(PidInfo info) {
    final nominal = double.tryParse(info.dn);
    final size = outer ? info.outerDiameterMm : nominal;
    if (maximum > 0 && size != null && size.isFinite && size > 0) return 2.7 * size / maximum;
    return math.sqrt((nominal ?? 25).clamp(5, 250) / 25).clamp(.52, 2.7);
  }
}

/// Two verified neighbouring centreline sections share a single oblique
/// cross-section at a turn. This depicts continuity without adding a fitting.
Map<(PipeTrace, bool), double> _pipeMiters(
    List<PipeTrace> parts, double baseRadius, PidBoreScale bores) {
  final endpoints = <Offset, List<(PipeTrace, bool)>>{};
  for (final t in parts.where((t) => t.info.kind == PidKind.pipe && t.length > 0)) {
    (endpoints[Offset(t.x1, t.y1)] ??= []).add((t, true));
    (endpoints[Offset(t.x2, t.y2)] ??= []).add((t, false));
  }
  final miters = <(PipeTrace, bool), double>{};
  for (final pair in endpoints.values.where((p) => p.length == 2)) {
    final (a, aStart) = pair.first;
    final (b, bStart) = pair.last;
    final left = a.info, right = b.info;
    if (a.ink != b.ink ||
        left.route.isEmpty ||
        left.route != right.route ||
        left.dn != right.dn ||
        left.odConflict ||
        right.odConflict ||
        left.wallConflict ||
        right.wallConflict ||
        left.dnOrigin == 'conflict' ||
        right.dnOrigin == 'conflict' ||
        left.outerDiameterMm != right.outerDiameterMm ||
        left.wallMm != right.wallMm) {
      continue;
    }
    final u = Offset(a.x2 - a.x1, a.y2 - a.y1) / a.length,
        v = Offset(b.x2 - b.x1, b.y2 - b.y1) / b.length;
    final other = aStart == bStart ? -v : v;
    final dot = u.dx * other.dx + u.dy * other.dy;
    if (dot < -.5) continue;
    final slope = (other.dx * u.dy - other.dy * u.dx) / (1 + dot);
    final radius = baseRadius * bores.factor(left);
    if (slope.abs() * radius > math.min(a.length, b.length) * .45) continue;
    miters[(a, aStart)] = slope;
    miters[(b, bStart)] = -slope;
  }
  return miters;
}

class PipeMesh {
  /// Ports with a located axis on a uniquely identified, drawn vessel shell.
  /// Ports only mentioned in a schedule remain available in the equipment list.
  static PipeMesh? withLocatedNozzles(PipeTrace vessel, List<PipeTrace> all) {
    final outline = _sideOutline(vessel);
    final owner = vessel.info.tag;
    if (outline == null ||
        owner.isEmpty ||
        all
                .where((t) =>
                    t.info.tag == owner &&
                    (t.info.kind == PidKind.equipment ||
                        industrialFamilies.containsKey(t.info.kind)))
                .length !=
            1) {
      return null;
    }
    final ports = all
        .where((t) =>
            t.info.kind == PidKind.nozzle &&
            t.info.to == owner &&
            t.info.tag.isNotEmpty &&
            t.length > 0 &&
            t.info.source != PidSource.candidate)
        .toList();
    final counts = <String, int>{};
    for (final p in ports) {
      counts.update(p.info.tag, (n) => n + 1, ifAbsent: () => 1);
    }
    ports.removeWhere((p) => counts[p.info.tag] != 1);
    if (ports.isEmpty) return null;
    ports.sort((a, b) => (int.tryParse(a.info.tag.replaceAll(RegExp(r'[^0-9]'), '')) ?? 0)
        .compareTo(int.tryParse(b.info.tag.replaceAll(RegExp(r'[^0-9]'), '')) ?? 0));
    return PipeMesh([vessel, ...ports], referenceRadius: outline.width * .038);
  }

  Rect? vectorBounds;
  PipeMesh(this.parts,
      {this.industry = PidIndustry.general,
      double? referenceRadius,
      PidBoreScale? boreScale,
      bool uprightAngleValve = false,
      EvrbMember? evrbMember})
      : bores = boreScale ?? PidBoreScale.from(parts) {
    if (parts.isEmpty) return;
    bounds = Rect.fromPoints(
        Offset(parts.first.x1, parts.first.y1), Offset(parts.first.x2, parts.first.y2));
    for (final p in parts) {
      bounds = bounds.expandToInclude(Rect.fromPoints(Offset(p.x1, p.y1), Offset(p.x2, p.y2)));
    }
    final vectorRadii = <double>[];
    for (final t in parts.where((t) => t.info.vectorKey.isNotEmpty)) {
      final r = Rect.fromPoints(Offset(t.x1, t.y1), Offset(t.x2, t.y2));
      vectorBounds = vectorBounds?.expandToInclude(r) ?? r;
      if (t.info.kind == PidKind.valve && t.length > 0) {
        vectorRadii.add(
            t.length * .105 / math.sqrt((double.tryParse(t.info.dn) ?? 25).clamp(5, 250) / 25));
      }
    }
    vectorRadii.sort();
    final knownPorts = <double>[];
    for (final t in parts) {
      final port = _profilePort(t.info), sizes = t.info.drawingReference?.portSizes;
      if (port != null && t.info.source == PidSource.engineering && t.length > 0 &&
          sizes != null && sizes.length == 2 && t.info.dn.isNotEmpty &&
          sizes.every((dn) => dn == t.info.dn)) {
        knownPorts.add(t.length * port / 100 / bores.factor(t.info));
      }
    }
    knownPorts.sort();
    radius = referenceRadius ??
        (vectorRadii.isEmpty ? null : vectorRadii[vectorRadii.length ~/ 2]) ??
        (knownPorts.isEmpty ? null : knownPorts[knownPorts.length ~/ 2]) ??
        math.max(1.0, bounds.longestSide) *
            (parts.any((t) => industrialFamilies.containsKey(t.info.kind)) && parts.length > 40
                ? .0018
                : .008);
    final miters = _pipeMiters(parts, radius, bores);
    final pipesByEnd = <Offset, List<PipeTrace>>{};
    for (final pipe
        in parts.where((p) => p.info.kind == PidKind.pipe && p.length > 0 && !p.info.needsReview)) {
      for (final point in [Offset(pipe.x1, pipe.y1), Offset(pipe.x2, pipe.y2)]) {
        (pipesByEnd[point] ??= []).add(pipe);
      }
    }
    final sectionOwners = {
      for (final p in parts)
        if (p.info.kind == PidKind.columnSection && p.info.to.isNotEmpty) p.info.to
    };
    final vessels = parts.where((p) => _shellRadius(p.info.kind) != null).toList();
    for (final t in parts) {
      if (t.length <= 0) continue;
      final len = t.length, dx = (t.x2 - t.x1) / len, dy = (t.y2 - t.y1) / len;
      final r = radius * bores.factor(t.info);
      ModelPoint point(double u, double v, double z) =>
          (x: t.x1 + dx * u - dy * v, y: t.y1 + dy * u + dx * v, z: z);
      void axial(double start, double end, double r1, double r2, int color, {double z = 0}) {
        TubeRing ring(double u, double rad) => List.generate(16,
            (i) => point(u, rad * math.cos(i * math.pi / 8), z + rad * math.sin(i * math.pi / 8)));
        tubes.add((line: t, a: ring(start, r1), b: ring(end, r2), material: color, capped: true));
      }

      void vertical(double u, double z1, double z2, double r1, double r2, int color) {
        TubeRing ring(double z, double rad) => List.generate(16,
            (i) => point(u + rad * math.cos(i * math.pi / 8), rad * math.sin(i * math.pi / 8), z));
        tubes.add((line: t, a: ring(z1, r1), b: ring(z2, r2), material: color, capped: true));
      }

      switch (t.info.kind) {
        case PidKind.pipe:
          final startSlope = miters[(t, true)], endSlope = miters[(t, false)];
          TubeRing ring(double position, double radius) => List.generate(16, (i) {
                final lateral = radius * math.cos(i * math.pi / 8);
                final shift = position == 0 ? startSlope : endSlope;
                return point(
                    position + (shift ?? 0) * lateral, lateral, radius * math.sin(i * math.pi / 8));
              });
          final inside = t.info.insideDiameterMm;
          final innerRadius = inside == null ? r * .78 : r * inside / t.info.outerDiameterMm!;
          final outerStart = ring(0, r),
              outerEnd = ring(len, r),
              innerStart = ring(0, innerRadius),
              innerEnd = ring(len, innerRadius);
          for (final (a, b, material) in [
            (outerStart, outerEnd, 0),
            if (endSlope == null) (outerEnd, innerEnd, 1),
            (innerEnd, innerStart, 6),
            if (startSlope == null) (innerStart, outerStart, 1)
          ]) {
            tubes.add((line: t, a: a, b: b, material: material, capped: false));
          }
        case PidKind.tee:
        case PidKind.reducer:
        case PidKind.blindFlange:
        case PidKind.flange:
        case PidKind.restrictionOrifice:
        case PidKind.plug:
        case PidKind.manhole:
        case PidKind.flowArrow:
        case PidKind.offPage:
          (double, double)? joined;
          if (t.info.kind == PidKind.reducer && !uprightAngleValve && !t.info.needsReview) {
            final start = pipesByEnd[Offset(t.x1, t.y1)]?.singleOrNull;
            final end = pipesByEnd[Offset(t.x2, t.y2)]?.singleOrNull;
            if (start != null &&
                end != null &&
                start.info.dn.isNotEmpty &&
                end.info.dn.isNotEmpty &&
                start.info.dn != end.info.dn) {
              joined = (radius * bores.factor(start.info), radius * bores.factor(end.info));
            }
          }
          _pipingModel(t, point, tubes,
              detail: uprightAngleValve, industry: industry, joinedRadii: joined);
        case PidKind.nozzle:
          final (neckStart, neckEnd) = _nozzleSpan(t, vessels);
          // The source identifies a connection. Its end preparation and wall are unspecified.
          final outer = uprightAngleValve ? len * .18 : r;
          final inner = outer * .84;
          TubeRing rim(double u, double rad) => List.generate(32, (i) {
                final a = i * math.pi / 16;
                return point(u, rad * math.cos(a), rad * math.sin(a));
              });
          final a = rim(neckStart, outer),
              b = rim(neckEnd, outer),
              c = rim(neckEnd, inner),
              d = rim(neckStart, inner);
          for (final (from, to, material) in [(a, b, 8), (b, c, 8), (c, d, 10), (d, a, 8)]) {
            tubes.add((line: t, a: from, b: to, material: material, capped: false));
          }
        case PidKind.valve:
          if (t.info.butterflyCatalog case final sku?) {
            final unit = uprightAngleValve ? len / sku.faceToFaceMm :
                math.min(len / sku.faceToFaceMm, 2 * r / sku.diameterMm);
            final face = sku.faceToFaceMm * unit / 2;
            if (len / 2 - face > .01) {
              for (final side in [-1.0, 1.0]) {
                spanGuides.add((line: t, from: point(len/2+side*face,0,0),
                    to: point(len/2+side*len/2,0,0)));
              }
            }
            _vfyLgModel(t, sku, (x,y,z) => point(len/2+x*unit,y*unit,z*unit), tubes);
            break;
          }
          if ([
            ValveType.ball,
            ValveType.plug,
            ValveType.globe,
            ValveType.butterfly,
            ValveType.safety,
            ValveType.diaphragm
          ].contains(t.info.displayedValve) || t.info.isSwingCheck) {
            double? radial;
            final nominalPort = _profilePort(t.info);
            final ref = t.info.drawingReference;
            if (!uprightAngleValve && nominalPort != null && ref != null &&
                ref.portSizes.length == 2 && t.info.dn.isNotEmpty &&
                ref.portSizes.every((s) => s == t.info.dn)) {
              final neighbours = [
                for (final end in [Offset(t.x1,t.y1),Offset(t.x2,t.y2)])
                  if (pipesByEnd[end]?.singleOrNull case final pipe?)
                    if (pipe.info.drawingReference?.file == ref.file &&
                        pipe.info.drawingReference!.links.any((link) => link.itemId == ref.id))
                      pipe
              ];
              if (neighbours.isNotEmpty && neighbours.every((p) => p.info.dn == t.info.dn) &&
                  neighbours.map((p) => bores.factor(p.info)).toSet().length == 1) {
                radial = radius * bores.factor(neighbours.first.info) / nominalPort;
              }
            }
            _pipingModel(t, point, tubes, detail: uprightAngleValve, industry: industry, radialScale: radial);
            break;
          }
          if (t.info.displayedValve == ValveType.angle) {
            final unit = len / 90, sign = t.info.mirrored ? -1.0 : 1.0;
            final valve = AngleValveModel(t, (x, y, z) {
              final u = len / 2 + x * unit;
              return uprightAngleValve
                  ? point(u, y * unit, z * unit)
                  : point(len / 2 - z * unit, sign * x * unit, -sign * y * unit);
            }, tubes);
            valve.build();
            break;
          }
          final body = math.max(r * 1.7, len * .19);
          axial(0, len * .20, r, r, 1);
          axial(len * .80, len, r, r, 1);
          if (t.info.valveType == ValveType.unknown && t.info.source == PidSource.reviewed) {
            axial(len * .14, len * .34, r, body, 7);
            axial(len * .34, len * .66, body, body, 7);
            axial(len * .66, len * .86, body, r, 7);
            vertical(len * .5, 0, body * 1.2, body * .64, body * .56, 8);
            vertical(len * .5, body * 1.2, body * 1.85, body * .48, body * .39, 7);
          } else {
            axial(len * .16, len * .46, r, body, 2);
            axial(len * .46, len * .54, body, body, 2);
            axial(len * .54, len * .84, body, r, 2);
            if (t.info.valveType == ValveType.gate) {
              vertical(len / 2, 0, body * 1.6, body * .85, r * .7, 2);
            }
            if (t.info.valveType == ValveType.check) {
              vertical(len * .62, 0, body * 1.18, r, r * 1.25, 1);
            }
          }
          if (t.info.drive != ValveDrive.unknown) {
            vertical(len / 2, body * .65, body * 1.8, r * .36, r * .36, 1);
            if (t.info.drive == ValveDrive.actuator) {
              vertical(len / 2, body * 1.7, body * 3, r, r, 3);
            }
            if (t.info.drive == ValveDrive.lever) {
              axial(len * .48, len * 1.12, r * .38, r * .38, 3, z: body * 1.8);
            }
            if (t.info.drive == ValveDrive.wheel) {
              final outer = body * 1.3, thick = r * .25, z = body * 1.8;
              for (var i = 0; i < 16; i++) {
                TubeRing section(int k) => List.generate(8, (j) {
                      final a = k * math.pi / 8,
                          b = j * math.pi / 4,
                          rr = outer + thick * math.cos(b);
                      return point(
                          len / 2 + rr * math.cos(a), rr * math.sin(a), z + thick * math.sin(b));
                    });
                tubes.add((line: t, a: section(i), b: section(i + 1), material: 3, capped: true));
              }
              axial(len / 2 - outer, len / 2 + outer, thick, thick, 3, z: z);
            }
          }
        case PidKind.plateExchanger:
        case PidKind.tubeExchanger:
        case PidKind.shellPlate:
        case PidKind.reciprocatingPump:
        case PidKind.pump:
        case PidKind.coolerBank:
        case PidKind.fan:
        case PidKind.screwCompressor:
        case PidKind.oilSeparator:
        case PidKind.tank:
        case PidKind.processColumn:
        case PidKind.columnSection:
        case PidKind.vessel:
          final photoPump = t.info.kind == PidKind.pump &&
              t.info.equipmentReference?.fromPhoto == true &&
              t.info.equipmentReference?.opposedPortsOnSymbol != true &&
              t.info.tag.isNotEmpty &&
              !uprightAngleValve;
          final end1 = Offset(t.x1, t.y1), end2 = Offset(t.x2, t.y2);
          bool suctionAt(Offset end) => (pipesByEnd[end] ?? const <PipeTrace>[])
              .any((p) => p.info.to == t.info.tag && p.info.route == t.info.from);
          final reversed = photoPump && suctionAt(end2) && !suctionAt(end1);
          // A plunger pump's process nozzles belong to its fluid end. Where
          // the P&ID explicitly anchors one at an axial end of its symbol,
          // turn the representative manifold towards that point. Exact port
          // elevations and the crankcase footprint remain schematic.
          final manifoldPorts=<PipeTrace>[];
          if (!uprightAngleValve && t.info.kind==PidKind.reciprocatingPump && t.info.drawingReference!=null) {
            for(final port in parts.where((p)=>p.info.kind==PidKind.nozzle &&
                p.info.source==PidSource.engineering && p.info.drawingReference?.ownerId==t.info.drawingReference!.id &&
                p.info.drawingReference?.file==t.info.drawingReference!.file)) {
              final at=Offset(port.x1,port.y1);
              if(math.min((at-end1).distance,(at-end2).distance)>len*.025 || port.length<=0) continue;
              final axial=((port.x2-port.x1)*dx+(port.y2-port.y1)*dy)/port.length;
              if(axial.abs()>.98)manifoldPorts.add(port);
            }
          }
          ModelPoint equipmentPoint(double u, double v, double z) {
            if(manifoldPorts.isNotEmpty)return point(len*.5+v,len*.65-u,z);
            return reversed ? point(len - u, -v, z) : point(u,v,z);
          }
          _industrialMesh(t, equipmentPoint, tubes, industry,
              detail: uprightAngleValve && parts.length == 1,
              cutaway: sectionOwners.contains(t.info.tag),
              profile: !uprightAngleValve && parts.length > 1 ? _sideOutline(t) : null);
          for(final port in manifoldPorts){
            final origin=Offset(port.x1,port.y1);
            final sign=(origin-end1).distance<(origin-end2).distance?-1.0:1.0;
            spanGuides.add((line:port,from:(x:port.x1,y:port.y1,z:0.0),
                to:equipmentPoint(len*.65,sign*len*.21,0)));
          }
          // Connect the verified discharge trace to the illustrative nozzle with
          // a guide. The photograph establishes the connection, not its elevation.
          if (photoPump) {
            final lines = parts.where((p) =>
                p.info.kind == PidKind.pipe &&
                !p.info.needsReview &&
                p.info.from == t.info.tag &&
                p.info.route == t.info.to);
            if (lines.length == 1) {
              final pipe = lines.single;
              final center = (end1 + end2) * .5;
              final a = Offset(pipe.x1, pipe.y1), b = Offset(pipe.x2, pipe.y2);
              final da = (a - center).distance, db = (b - center).distance;
              if ((da - db).abs() < .01 || math.min(da, db) > len) break;
              final joint = da < db ? a : b;
              spanGuides.add((
                line: t,
                from: equipmentPoint(
                    len * .23,
                    len * (industry == PidIndustry.pharmaceutical ? .09 : .08),
                    len * (industry == PidIndustry.pharmaceutical ? .36 : .34)),
                to: (x: joint.dx, y: joint.dy, z: 0.0)
              ));
            }
          }
        case PidKind.evrb:
          // A multi-symbol EVRB box spans a sequence of functions on paper.
          // Its drawing width is not the physical length of the single manifold.
          final span = parts.length > 1 && !uprightAngleValve && t.info.evidence != null
              ? math.min(len, radius * 15)
              : len;
          final offset = (len - span) / 2, ratio = span / len;
          if (span < len - .01) {
            spanGuides.add((line: t, from: point(0, 0, 0), to: point(offset, 0, 0)));
            spanGuides.add((line: t, from: point(offset + span, 0, 0), to: point(len, 0, 0)));
          }
          buildEvrbMesh(
              t,
              (x, y, z) => point(
                  offset + x * ratio, (y + (span < len ? len * 8 / 150 : 0)) * ratio, z * ratio),
              tubes,
              evrbMember,
              evrbMembers);
        case PidKind.equipment:
          final x1 = math.min(t.x1, t.x2), x2 = math.max(t.x1, t.x2);
          final y1 = math.min(t.y1, t.y2), y2 = math.max(t.y1, t.y2);
          final w = math.max(3 * r, x2 - x1), h = math.max(3 * r, y2 - y1);
          TubeRing outline(double z) => [
                (x: x1, y: y1, z: z),
                (x: x1 + w, y: y1, z: z),
                (x: x1 + w, y: y1 + h, z: z),
                (x: x1, y: y1 + h, z: z)
              ];
          tubes.add((line: t, a: outline(-r * 4), b: outline(-r * .35), material: 4, capped: true));
        case PidKind.instrumentLine:
          // Instrument links are schematic strokes and carry no process pipe size.
          final step = math.max(len / 32, radius * 5);
          for (double u = 0; u < len; u += step) {
            axial(u, math.min(len, u + step * .62), r * .22, r * .22, 5);
          }
        case PidKind.drawingMark:
          // A drawing mark has a known position but no confirmed physical geometry.
          break;
        case PidKind.instrument:
          axial(0, len, r * .48, r * .48, 1);
          vertical(len, r * .1, r * 3, r * .5, r * .5, 1);
          vertical(len, r * 3, r * 4, r * 1.7, r * 1.7, 5);
      }
    }
  }
  final PidIndustry industry;
  final PidBoreScale bores;
  final List<PipeTrace> parts;
  Rect bounds = Rect.zero;
  double radius = 0;
  final tubes = <MeshSolid>[];
  final spanGuides = <({PipeTrace line, ModelPoint from, ModelPoint to})>[];
  final evrbMembers = <MeshSolid, EvrbMember>{};
  String toObj() {
    final out =
        StringBuffer('# Schematic geometry, arbitrary units. X/Z drawing plane; Y elevation.\n');
    var offset = 1;
    PipeTrace? previous;
    for (final tube in tubes) {
      if (tube.line != previous) {
        previous = tube.line;
        final t = tube.line;
        final tag = [
          t.info.kind.name,
          t.info.tag,
          t.info.dn.isEmpty ? '' : 'DN${t.info.dn}',
          (parts.indexOf(t) + 1).toString()
        ].where((v) => v.isNotEmpty).join('_').replaceAll(RegExp(r'[^a-zA-Z0-9_.-]'), '_');
        out.writeln('o $tag');
        out.writeln('# route ${t.info.route.replaceAll(RegExp(r'[\r\n]'), ' ')}');
      }
      final n = tube.a.length;
      for (final p in [...tube.a, ...tube.b]) {
        out.writeln(
            'v ${p.x.toStringAsFixed(4)} ${p.z.toStringAsFixed(4)} ${(-p.y).toStringAsFixed(4)}');
      }
      for (var i = 0; i < n; i++) {
        final j = (i + 1) % n;
        out.writeln('f ${offset + i} ${offset + j} ${offset + n + j} ${offset + n + i}');
      }
      if (tube.capped) {
        out.writeln('f ${List.generate(n, (i) => offset + n - 1 - i).join(' ')}');
        out.writeln('f ${List.generate(n, (i) => offset + n + i).join(' ')}');
      }
      offset += n * 2;
    }
    for (final g in spanGuides) {
      out.writeln('# Schematic extent on P&ID, not a physical length');
      out.writeln('g schematic_extent_${parts.indexOf(g.line) + 1}');
      for (final p in [g.from, g.to]) {
        out.writeln(
            'v ${p.x.toStringAsFixed(4)} ${p.z.toStringAsFixed(4)} ${(-p.y).toStringAsFixed(4)}');
      }
      out.writeln('l $offset ${offset + 1}');
      offset += 2;
    }
    for (final t in parts.where((t) => t.info.kind == PidKind.drawingMark)) {
      final tag = t.info.tag.replaceAll(RegExp(r'[^a-zA-Z0-9_.-]'), '_');
      out.writeln('o drawingMark_${tag}_${parts.indexOf(t) + 1}');
      out.writeln('v ${(t.x1 + t.x2) / 2} 0 ${-(t.y1 + t.y2) / 2}');
      out.writeln('p ${offset++}');
    }
    return out.toString();
  }
}
