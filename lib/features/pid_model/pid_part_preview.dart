import '../../widgets/workshop_app_bar.dart';
import 'dart:math' as math;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import '../../i18n/app_language.dart';
import 'pid_mesh.dart';
import 'pid_viewport.dart';

typedef _Pose = ({double yaw, double pitch, double zoom});

class PidPartPreview extends StatefulWidget {
  const PidPartPreview(
      {super.key,
      required this.mesh,
      required this.title,
      required this.yaw,
      required this.pitch,
      required this.scale,
      required this.height});
  final PipeMesh mesh;
  final String title;
  final double yaw, pitch, scale, height;
  @override
  State<PidPartPreview> createState() => _PidPartPreviewState();
}

class _PidPartPreviewState extends State<PidPartPreview> {
  _Pose get home => (yaw: widget.yaw, pitch: widget.pitch, zoom: widget.scale);
  late final pose = ValueNotifier<_Pose>(home);
  double initialScale = 1;
  String tr(String pl, String en) => context.tr(pl: pl, en: en);

  @override
  void dispose() {
    pose.dispose();
    super.dispose();
  }

  void move(double dx, double dy, {double? zoom}) {
    final current = pose.value;
    pose.value = (
      yaw: (current.yaw + dx * .014) % (2 * math.pi),
      pitch: (current.pitch - dy * .012).clamp(-1.45, 1.45),
      zoom: (zoom ?? current.zoom).clamp(.5, 3.2)
    );
  }

  Widget scene({required bool full}) => ValueListenableBuilder<_Pose>(
      valueListenable: pose,
      builder: (ctx, v, _) {
        final canvas = CustomPaint(
            key: ValueKey(full ? 'part-full-model' : 'part-card-model'),
            painter: PipeModelPainter(widget.mesh, v.yaw, v.pitch, v.zoom, showLabels: false),
            child: const SizedBox.expand());
        return ColoredBox(
            color: const Color(0xff111b26),
            child: full
                ? Listener(
                    onPointerSignal: (e) {
                      if (e is PointerScrollEvent) {
                        GestureBinding.instance.pointerSignalResolver.register(e,
                            (_) => move(0, 0, zoom: v.zoom * math.exp(-e.scrollDelta.dy * .0015)));
                      }
                    },
                    child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onDoubleTap: () => pose.value = home,
                        onScaleStart: (_) => initialScale = v.zoom,
                        onScaleUpdate: (g) => move(g.focalPointDelta.dx, g.focalPointDelta.dy,
                            zoom: initialScale * g.scale),
                        child: canvas))
                : GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onHorizontalDragUpdate: (g) => move(g.delta.dx, 0),
                    child: canvas));
      });

  Future<void> expand() => showDialog<void>(
      context: context,
      builder: (ctx) => Dialog.fullscreen(
          child: Scaffold(
              appBar: workshopAppBar(context,leading: const CloseButton(), title: Text(widget.title)),
              body: SafeArea(
                  child: Column(children: [
                Expanded(
                    child:
                        Center(child: AspectRatio(aspectRatio: 4 / 3, child: scene(full: true)))),
                Wrap(alignment: WrapAlignment.center, children: [
                  IconButton(
                      tooltip: tr('Obróć część w lewo', 'Turn part left'),
                      icon: const Icon(Icons.rotate_left),
                      onPressed: () => move(-36, 0)),
                  IconButton(
                      tooltip: tr('Oddal część', 'Zoom out'),
                      icon: const Icon(Icons.zoom_out),
                      onPressed: () => move(0, 0, zoom: pose.value.zoom / 1.18)),
                  IconButton(
                      tooltip: tr('Przywróć widok części', 'Reset part view'),
                      icon: const Icon(Icons.center_focus_strong),
                      onPressed: () => pose.value = home),
                  IconButton(
                      tooltip: tr('Przybliż część', 'Zoom in'),
                      icon: const Icon(Icons.zoom_in),
                      onPressed: () => move(0, 0, zoom: pose.value.zoom * 1.18)),
                  IconButton(
                      tooltip: tr('Obróć część w prawo', 'Turn part right'),
                      icon: const Icon(Icons.rotate_right),
                      onPressed: () => move(36, 0)),
                ]),
              ])))));

  @override
  Widget build(BuildContext context) => ClipRRect(
      borderRadius: BorderRadius.circular(10),
      child: SizedBox(
          height: widget.height,
          width: double.infinity,
          child: Stack(fit: StackFit.expand, children: [
            scene(full: false),
            Positioned(
                top: 4,
                right: 4,
                child: IconButton(
                    tooltip: tr('Obejrzyj część w 3D', 'Inspect part in 3D'),
                    onPressed: expand,
                    color: Colors.white,
                    style: IconButton.styleFrom(backgroundColor: const Color(0xcc263341)),
                    icon: const Icon(Icons.fullscreen, size: 21))),
          ])));
}
