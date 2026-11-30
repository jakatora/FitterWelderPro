import 'pid_info.dart';
import 'pid_reader.dart';

/// Indexes only relationships recorded on this drawing. Two nozzles can have
/// the same tag on different vessels, so resolve them within their equipment.
class PidRoutes {
  PidRoutes(List<PipeTrace> parts) {
    final equipment = <String, List<PipeTrace>>{};
    final nozzles = <(String, String), List<PipeTrace>>{};
    final pipeRoutes = <String>{};
    for (final part in parts) {
      final info = part.info;
      if (info.kind == PidKind.pipe && info.route.isNotEmpty) pipeRoutes.add(info.route);
      if (info.tag.isEmpty) continue;
      if (info.kind == PidKind.nozzle) {
        (nozzles[(info.to, info.tag)] ??= []).add(part);
      } else if (info.kind == PidKind.equipment || industrialFamilies.containsKey(info.kind)) {
        (equipment[info.tag] ??= []).add(part);
      }
    }
    void add(String route, PipeTrace part) {
      if (!pipeRoutes.contains(route)) return;
      (_parts[route] ??= {}).add(part);
      (_routes[part] ??= {}).add(route);
    }

    for (final part in parts) {
      final info = part.info;
      add(info.route, part);
      for (final r in info.drawingReference?.routes ?? const <String>[]) {
        add(r, part);
      }
      for (final endpoint in [info.from, info.to].where((e) => e.isNotEmpty)) {
        if (info.kind != PidKind.pipe) add(endpoint, part);
        if (info.kind != PidKind.pipe || info.route.isEmpty) continue;
        final names = endpoint.split('/').map((s) => s.trim()).toList();
        if (names.length > 2) continue;
        final devices = equipment[names.first];
        if (devices != null && devices.length > 1) continue;
        if (devices != null) add(info.route, devices.single);
        if (names.length == 2) {
          final ports = nozzles[(names.first, names.last)];
          if (ports?.length == 1) add(info.route, ports!.single);
        }
      }
    }
  }
  final _parts = <String, Set<PipeTrace>>{};
  final _routes = <PipeTrace, Set<String>>{};
  List<PipeTrace> partsOf(String route) => _parts[route]?.toList() ?? [];
  Iterable<String> forPart(PipeTrace part) => _routes[part] ?? const <String>{};
  String title(String route, bool polish) {
    final match = RegExp(r'^L-(\d+)$').firstMatch(route);
    if (match != null && !partsOf(route).any((p) => p.info.tag == route)) {
      return '${polish ? 'Trasa na szkicu' : 'Traced line'} ${match[1]}';
    }
    return route;
  }
}
