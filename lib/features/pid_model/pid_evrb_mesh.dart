import 'dart:math' as math;
import 'pid_mesh.dart';
import 'pid_catalog.dart';
import 'pid_reader.dart';

enum EvrbMember {
  check(
      'Moduł odcinająco-zwrotny',
      'Stop/check module',
      'Pod kołpakiem znajduje się trzpień modułu odcinająco-zwrotnego.',
      'The cap covers the spindle of the stop/check module.'),
  sight('Wziernik', 'Sight glass', 'Szkło w bocznej ścianie bloku pozwala obserwować medium.',
      'A window in the service face shows the medium inside.'),
  solenoid(
      'Tuleja elektromagnesu',
      'Armature tube',
      'Tuleja prowadzi zworę elektromagnesu. Na tuleję nasuwa się cewkę.',
      'The tube guides the armature. The coil fits over the tube.'),
  filter(
      'Filtr zanieczyszczeń',
      'Strainer',
      'Korek na bocznej ścianie zapewnia dostęp do wkładu filtra.',
      'The service plug provides access to the strainer.'),
  regulator(
      'Moduł odcinająco-regulacyjny',
      'Stop/regulating module',
      'Kołpak osłania trzpień służący do ręcznej nastawy przepływu.',
      'The cap covers the spindle for manual flow adjustment.'),
  secondRegulator(
      'Drugi moduł odcinająco-regulacyjny',
      'Second stop/regulating module',
      'To drugi moduł ręcznej nastawy w tym samym korpusie.',
      'The same housing contains a second manual adjustment module.'),
  blind(
      'Zaślepka gniazda',
      'Blanking plug',
      'W tej wersji gniazdo pośrodku bloku zajmuje zaślepka.',
      'This version has a blanking plug in the central position.'),
  pilotNo('Pilot normalnie otwarty (NO)', 'Normally open pilot (NO)',
      'Bez zasilania ten pilot pozostaje otwarty.', 'This pilot is open when de-energized.'),
  pilotNc('Pilot normalnie zamknięty (NC)', 'Normally closed pilot (NC)',
      'Bez zasilania ten pilot pozostaje zamknięty.', 'This pilot is closed when de-energized.');

  static List<EvrbMember> forVersion(EvrbVersion? version) => switch (version) {
        EvrbVersion.twoPilots => const [pilotNo, pilotNc],
        _ => [
            version == EvrbVersion.doubleRegulator ? secondRegulator : check,
            sight,
            version == EvrbVersion.blind ? blind : solenoid,
            filter,
            regulator
          ],
      };

  const EvrbMember(this.pl, this.en, this.detailPl, this.detailEn);
  final String pl, en, detailPl, detailEn;
}

const evrbProductUrl =
    'https://designcenter.danfoss.com/products/climate-solutions-for-cooling/valves/solenoid-valves/solenoid-valves-ammonia-and-fluorinated-refrigerants/evrb/p/032F3282';

// Exterior reference: the product-page illustration (EVRB family) and Danfoss
// AI545818126633, pp. 3 and 5. The P&ID trace specifies placement, not physical scale.
void buildEvrbMesh(PipeTrace part, ModelPoint Function(double, double, double) place,
    List<MeshSolid> solids, EvrbMember? focus, Map<MeshSolid, EvrbMember> owners) {
  const body = 14, chrome = 15, satin = 16, shadow = 10, seal = 9;
  final scale = part.length / 150;
  ModelPoint p(double x, double y, double z) => place(x * scale, y * scale, z * scale);
  final version = EvrbVersion.find(part.info.article);
  EvrbMember? owner;
  void band(TubeRing a, TubeRing b, int material, {bool capped = false}) {
    if (focus != null && focus != owner) return;
    final solid = (line: part, a: a, b: b, material: material, capped: capped);
    solids.add(solid);
    if (owner case final m?) owners[solid] = m;
  }

  // Revolved sections share the same coordinate frame on the top deck and
  // service face. Six-sided sections retain the wrench flats of the cartridges.
  void profile(double x, double lateral, List<(double, double)> stations, int material,
      {int sides = 32, bool service = false, bool cap = false}) {
    TubeRing ring(double station, double r) => List.generate(sides, (i) {
          final a = 2 * math.pi * i / sides;
          return service
              ? p(x + r * math.cos(a), -station, lateral + r * math.sin(a))
              : p(x + r * math.cos(a), lateral + r * math.sin(a), station);
        });
    for (var i = 1; i < stations.length; i++) {
      band(ring(stations[i - 1].$1, stations[i - 1].$2), ring(stations[i].$1, stations[i].$2),
          material,
          capped: cap && i == stations.length - 1);
    }
  }

  // The 032F3282 product page confirms the two functions and body material,
  // but only illustrates a different part number. Keep its graphic schematic.
  if (version == EvrbVersion.twoPilots) {
    if (focus == null) {
      TubeRing section(double x) => [p(x, -22, -11), p(x, 22, -11), p(x, 22, 14), p(x, -22, 14)];
      for (var i = 0; i < 6; i++) {
        band(section(i * 25.0), section((i + 1) * 25.0), satin, capped: i == 0 || i == 5);
      }
    }
    for (final (x, member) in [(46.0, EvrbMember.pilotNo), (104.0, EvrbMember.pilotNc)]) {
      owner = member;
      profile(x, 0, [(14, 14), (17, 15), (22, 15), (24, 13)], chrome, sides: 6, cap: true);
      profile(x, 0, [(24, 8), (27, 8), (28, 7), (59, 7), (60, 6.2)], chrome, cap: true);
    }
    return;
  }

  // Horizontal ports sit near the base. Keep their axes on the source trace.
  const low = -10.0, deck = 35.0;
  TubeRing wall(double x) => [p(x, -24, low), p(x, 24, low), p(x, 24, deck), p(x, -24, deck)];
  if (focus == null) {
    // Short strips also keep the painter's depth sort local to each fitting.
    for (var i = 0; i < 10; i++) {
      band(wall(i * 15.0), wall((i + 1) * 15.0), body);
    }
    for (final end in [0.0, 150.0]) {
      final sign = end == 0 ? -1.0 : 1.0;
      // Each annulus occupies its own region on the end face. The bores are
      // recessed into the actual surface, so they remain visible after export.
      void port(double y0, double y1, double y, double z, double outer) {
        final angles = [
          for (var i = 0; i < 32; i++) i * 2 * math.pi / 32,
          for (final side in [y0, y1])
            for (final level in [low, deck]) math.atan2(level - z, side - y) % (2 * math.pi)
        ]..sort();
        final ordered = sign > 0 ? angles : angles.reversed;
        TubeRing ring(double x, double radius) =>
            [for (final a in ordered) p(x, y + radius * math.cos(a), z + radius * math.sin(a))];
        final edge = <ModelPoint>[];
        for (final a in ordered) {
          final v = math.cos(a), h = math.sin(a);
          final run = v == 0 ? double.infinity : (v > 0 ? y1 - y : y0 - y) / v;
          final rise = h == 0 ? double.infinity : (h > 0 ? deck - z : low - z) / h;
          final k = math.min(run, rise);
          edge.add(p(end, y + v * k, z + h * k));
        }
        final lip = ring(end, outer);
        band(edge, lip, body);
        band(lip, ring(end + sign * .6, outer * .91), chrome);
        band(ring(end + sign * .6, outer * .91), ring(end, outer * .72), satin);
        band(ring(end, outer * .72), ring(end - sign * outer, outer * .72), shadow);
        band(ring(end - sign * outer, outer * .72), ring(end - sign * (outer + .5), outer * .71),
            shadow,
            capped: true);
      }

      port(-24, 1, -8, 0, 8.3);
      port(1, 24, 7.5, 10, 3.3);
    }
  }

  for (final (x, m) in [
    (22.0, version == EvrbVersion.doubleRegulator ? EvrbMember.secondRegulator : EvrbMember.check),
    (128.0, EvrbMember.regulator)
  ]) {
    owner = m;
    profile(x, 0, [(35, 15), (37, 17)], satin);
    profile(x, 0, [(37, 17), (39, 18), (48, 18), (50, 15.8)], chrome, sides: 6, cap: true);
    profile(x, 0, [(49.9, 10.5), (53, 10.5), (54, 9.4), (57.5, 9.4)], satin);
    profile(x, 0, [(57, 10.2), (59, 11), (70, 11), (72.5, 9.8)], chrome, sides: 6, cap: true);
    profile(x, 0, [(70.7, 10.1), (73, 10.0), (90.3, 7.8), (92.3, 7.5), (93.2, 6.4)], chrome,
        cap: true);
  }
  if (version == EvrbVersion.blind) {
    owner = EvrbMember.blind;
    profile(75, 0, [(35, 11), (37, 12.5), (43, 12.5), (44.5, 11)], satin, sides: 6, cap: true);
  } else {
    owner = EvrbMember.solenoid;
    profile(75, 0, [(35, 11.4), (37, 12), (40, 12), (42, 10.2)], satin, sides: 6, cap: true);
    TubeRing plate(double z) => [p(63, -23, z), p(87, -23, z), p(87, 13, z), p(63, 13, z)];
    band(plate(41.5), plate(42.6), satin, capped: true);
    profile(75, 0, [(42.6, 8.4), (43.8, 8.4), (44.8, 7.1)], seal, cap: true);
    profile(
        75,
        0,
        [(44, 6.75), (83, 6.75), (83.8, 6.3), (85, 6.4), (85.8, 6.9), (87.7, 6.9), (89, 5.9)],
        chrome,
        cap: true);
  }
  owner = EvrbMember.sight;
  profile(46, 11, [(24, 13.8), (25, 14), (27, 14), (27.5, 12.5)], satin, service: true, cap: true);
  profile(46, 11, [(27.5, 8.5), (28.1, 8.3)], shadow, service: true, cap: true);
  profile(46, 11, [(28.1, 6.9), (28.4, 6.7)], 12, service: true, cap: true);
  for (final x in [36.1, 55.9]) {
    profile(x, 11, [(27.4, 1.3), (27.8, 1.3)], shadow, service: true, cap: true);
  }
  owner = EvrbMember.filter;
  profile(92, 11, [(24, 15), (25, 17), (27, 17)], satin, service: true);
  profile(92, 11, [(26, 16.7), (28, 17.5), (34.5, 17.5), (36, 15.3)], chrome,
      sides: 6, service: true, cap: true);
}
