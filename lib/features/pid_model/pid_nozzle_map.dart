import '../../widgets/workshop_app_bar.dart';
import 'package:flutter/material.dart';
import '../../i18n/app_language.dart';
import 'pid_mesh.dart';
import 'pid_reader.dart';
import 'pid_routes.dart';
import 'pid_viewport.dart';

class PidNozzleMap extends StatefulWidget {
  const PidNozzleMap({super.key, required this.mesh, required this.routes});
  final PipeMesh mesh;
  final PidRoutes routes;

  @override
  State<PidNozzleMap> createState() => _PidNozzleMapState();
}

class _PidNozzleMapState extends State<PidNozzleMap> {
  late PipeTrace selected = widget.mesh.parts[1];
  double yaw = -.12, pitch = 1.08, zoom = 1;
  double startingZoom = 1;

  @override
  Widget build(BuildContext context) {
    final pl = context.language == AppLanguage.pl;
    String tr(String pol, String en) => pl ? pol : en;
    final vessel = widget.mesh.parts.first.info;
    final ports = widget.mesh.parts.skip(1);
    final painter = PipeModelPainter(widget.mesh, yaw, pitch, zoom,
        polish: pl, selected: selected, nozzleLabelsOnly: true);
    final lines = widget.routes.forPart(selected);
    final size = selected.info.dn;
    final reference = vessel.equipmentReference;
    final unplaced =
        reference?.ports.where((p) => !ports.any((t) => t.info.tag == p.tag)).length ?? 0;
    return Dialog.fullscreen(
        child: Scaffold(
            appBar: workshopAppBar(context,
                leading: const CloseButton(),
                title: Text(tr('Króćce · ${vessel.tag}', 'Nozzles · ${vessel.tag}')),
                actions: [
                  IconButton(
                      tooltip: tr('Przywróć widok', 'Reset view'),
                      onPressed: () => setState(() {
                            yaw = -.12;
                            pitch = 1.08;
                            zoom = 1;
                          }),
                      icon: const Icon(Icons.center_focus_strong))
                ]),
            body: SafeArea(
                child: Column(children: [
              Expanded(
                  child: Center(
                      child: AspectRatio(
                          aspectRatio: 4 / 3,
                          child: ColoredBox(
                              color: const Color(0xff111b26),
                              child: GestureDetector(
                                  behavior: HitTestBehavior.opaque,
                                  onTapUp: (e) {
                                    final hit = painter.pick(e.localPosition);
                                    if (hit != null && ports.contains(hit)) {
                                      setState(() => selected = hit);
                                    }
                                  },
                                  onScaleStart: (_) => startingZoom = zoom,
                                  onScaleUpdate: (g) => setState(() {
                                        yaw += g.focalPointDelta.dx * .012;
                                        pitch = (pitch - g.focalPointDelta.dy * .012)
                                            .clamp(-1.48, 1.48);
                                        zoom = (startingZoom * g.scale).clamp(.65, 2.8);
                                      }),
                                  child: CustomPaint(
                                      key: const ValueKey('nozzle-map-model'),
                                      painter: painter,
                                      child: const SizedBox.expand())))))),
              ConstrainedBox(
                  constraints: BoxConstraints(
                      maxWidth: 760, maxHeight: MediaQuery.sizeOf(context).height * .45),
                  child: SingleChildScrollView(
                      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                        Wrap(spacing: 7, children: [
                          for (final port in ports)
                            ChoiceChip(
                                label: Text(port.info.tag),
                                selected: identical(port, selected),
                                onSelected: (_) => setState(() => selected = port))
                        ]),
                        const SizedBox(height: 6),
                        Text(size.isEmpty ? selected.info.tag : '${selected.info.tag} · DN $size',
                            style: Theme.of(context).textTheme.titleLarge),
                        if (lines.isEmpty)
                          Text(tr('Dalsze połączenie do sprawdzenia', 'Connection to verify'))
                        else
                          Wrap(spacing: 8, children: [
                            for (final line in lines)
                              TextButton.icon(
                                  onPressed: () => Navigator.of(context).pop(line),
                                  icon: const Icon(Icons.route_outlined, size: 18),
                                  label: Text(tr('Pokaż trasę · ${widget.routes.title(line, true)}',
                                      'Show route · ${widget.routes.title(line, false)}')))
                          ]),
                        Text(
                            tr('Położenia króćców według symbolu na P&ID. Głębokość jest poglądowa.',
                                'Nozzle locations follow the P&ID symbol. Depth is illustrative.'),
                            style: Theme.of(context).textTheme.bodySmall),
                        if (unplaced > 0)
                          Text(
                              tr('Króćce bez ustalonego położenia ($unplaced) znajdziesz na liście urządzenia.',
                                  'The equipment list includes $unplaced nozzles without a located position.'),
                              style: Theme.of(context).textTheme.bodySmall),
                      ])))
            ]))));
  }
}
