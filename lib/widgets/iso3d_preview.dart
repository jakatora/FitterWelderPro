/// Interactive offline 3D pipe preview: orbit, zoom, pan and reset.
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../domain/iso3d/orbit_camera.dart';
import '../domain/iso3d/pipe_scene.dart';
import '../i18n/app_language.dart';

class Iso3dPreview extends StatefulWidget {
  const Iso3dPreview({super.key, required this.scene});

  final PipeScene scene;

  @override
  State<Iso3dPreview> createState() => Iso3dPreviewState();
}

class Iso3dPreviewState extends State<Iso3dPreview> {
  late OrbitCamera _camera;
  double? _pinchStartDistance;
  Offset? _lastFocal;

  @override
  void initState() {
    super.initState();
    _camera = OrbitCamera.fit(widget.scene);
  }

  @override
  void didUpdateWidget(covariant Iso3dPreview oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.scene, widget.scene)) {
      _camera = OrbitCamera.fit(widget.scene);
    }
  }

  void resetView() => setState(() => _camera = OrbitCamera.fit(widget.scene));

  void zoomBy(double factor) => setState(() {
        _camera = _camera.zoomBy(factor, sceneSpanMm: widget.scene.spanMm);
      });

  @override
  Widget build(BuildContext context) {
    final scene = widget.scene;
    return Column(
      children: [
        Expanded(
          child: GestureDetector(
            key: const Key('iso3d-canvas'),
            onScaleStart: (details) {
              _pinchStartDistance = _camera.distanceMm;
              _lastFocal = details.focalPoint;
            },
            onScaleUpdate: (details) {
              setState(() {
                if (details.pointerCount >= 2 && _pinchStartDistance != null) {
                  _camera = _camera
                      .copyWith(distanceMm: _pinchStartDistance)
                      .zoomBy(details.scale, sceneSpanMm: scene.spanMm);
                  final last = _lastFocal;
                  if (last != null) {
                    _camera = _camera.panBy(details.focalPoint - last);
                  }
                } else {
                  final last = _lastFocal;
                  if (last != null) {
                    final delta = details.focalPoint - last;
                    _camera = _camera.orbit(delta.dx, delta.dy);
                  }
                }
                _lastFocal = details.focalPoint;
              });
            },
            child: CustomPaint(
              painter: _Iso3dPainter(
                scene: scene,
                camera: _camera,
                brightness: Theme.of(context).brightness,
              ),
              child: const SizedBox.expand(),
            ),
          ),
        ),
        _Iso3dToolbar(
          onReset: resetView,
          onZoomIn: () => zoomBy(1.25),
          onZoomOut: () => zoomBy(0.8),
        ),
      ],
    );
  }
}

class _Iso3dToolbar extends StatelessWidget {
  const _Iso3dToolbar({
    required this.onReset,
    required this.onZoomIn,
    required this.onZoomOut,
  });

  final VoidCallback onReset, onZoomIn, onZoomOut;

  @override
  Widget build(BuildContext context) {
    String tr(String pl, String en) => context.tr(pl: pl, en: en);
    return Material(
      color: Theme.of(context).colorScheme.surface,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(8, 4, 8, 8),
        child: Wrap(
          spacing: 8,
          children: [
            OutlinedButton.icon(
              key: const Key('iso3d-reset'),
              onPressed: onReset,
              icon: const Icon(Icons.center_focus_strong),
              label: Text(tr('Reset widoku', 'Reset view')),
            ),
            IconButton(
              key: const Key('iso3d-zoom-in'),
              tooltip: tr('Powiększ', 'Zoom in'),
              onPressed: onZoomIn,
              icon: const Icon(Icons.zoom_in),
            ),
            IconButton(
              key: const Key('iso3d-zoom-out'),
              tooltip: tr('Pomniejsz', 'Zoom out'),
              onPressed: onZoomOut,
              icon: const Icon(Icons.zoom_out),
            ),
          ],
        ),
      ),
    );
  }
}

class _Iso3dPainter extends CustomPainter {
  _Iso3dPainter({
    required this.scene,
    required this.camera,
    required this.brightness,
  });

  final PipeScene scene;
  final OrbitCamera camera;
  final Brightness brightness;

  @override
  void paint(Canvas canvas, Size size) {
    final bg = brightness == Brightness.dark
        ? const Color(0xFF101614)
        : const Color(0xFFF4F7F5);
    canvas.drawRect(Offset.zero & size, Paint()..color = bg);
    if (scene.isEmpty) {
      final tp = TextPainter(
        text: TextSpan(
          text: 'Brak geometrii 3D',
          style: TextStyle(
            color: brightness == Brightness.dark ? Colors.white70 : Colors.black54,
            fontSize: 16,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(canvas, Offset((size.width - tp.width) / 2, size.height / 2));
      return;
    }

    _drawAxes(canvas, size);
    final solids = <_Solid>[];
    for (final run in scene.runs) {
      solids.addAll(_cylinder(run, size));
    }
    for (final fitting in scene.fittings) {
      solids.addAll(_fitting(fitting, size));
    }
    solids.sort((a, b) => b.depth.compareTo(a.depth));
    for (final solid in solids) {
      canvas.drawPath(solid.path, Paint()..color = solid.color);
      canvas.drawPath(
        solid.path,
        Paint()
          ..color = Colors.black.withValues(alpha: 0.25)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 0.8,
      );
    }
    _drawLabels(canvas, size);
    _drawCompass(canvas, size);
  }

  void _drawAxes(Canvas canvas, Size size) {
    final origin = scene.centre;
    final len = scene.spanMm * 0.18;
    final axes = scene.frame == PipeSceneFrame.geographic
        ? const [
            (PipeSceneVec.east, 'E', Color(0xFFD32F2F)),
            (PipeSceneVec.north, 'N', Color(0xFF2E7D32)),
            (PipeSceneVec.up, 'UP', Color(0xFF1565C0)),
          ]
        : const [
            (PipeSceneVec.east, '+I', Color(0xFFD32F2F)),
            (PipeSceneVec.north, '+II', Color(0xFF2E7D32)),
            (PipeSceneVec.up, '+III', Color(0xFF1565C0)),
          ];
    for (final (dir, label, color) in axes) {
      final a = camera.project(origin, size);
      final b = camera.project(origin + dir * len, size);
      if (a == null || b == null) continue;
      canvas.drawLine(
        a.screen,
        b.screen,
        Paint()
          ..color = color
          ..strokeWidth = 2,
      );
      _text(canvas, label, b.screen + const Offset(4, -8), color, 12);
    }
  }

  List<_Solid> _cylinder(PipeSceneRun run, Size size) {
    final axis = run.delta.unit;
    if (axis == null) return const [];
    final radius = math.max(8.0, run.odMm / 2);
    final n = _basis(axis);
    const sides = 12;
    final rings = <List<PipeSceneVec>>[];
    for (final end in [run.start, run.end]) {
      rings.add([
        for (var i = 0; i < sides; i++)
          end +
              n.u * (radius * math.cos(i * 2 * math.pi / sides)) +
              n.v * (radius * math.sin(i * 2 * math.pi / sides))
      ]);
    }
    final out = <_Solid>[];
    for (var i = 0; i < sides; i++) {
      final j = (i + 1) % sides;
      final pts = [rings[0][i], rings[0][j], rings[1][j], rings[1][i]];
      final projected = <Offset>[];
      var depth = 0.0;
      var ok = true;
      for (final p in pts) {
        final q = camera.project(p, size);
        if (q == null) {
          ok = false;
          break;
        }
        projected.add(q.screen);
        depth += q.depth;
      }
      if (!ok) continue;
      final path = Path()..addPolygon(projected, true);
      final shade = 0.45 + 0.4 * ((i / sides) - 0.5).abs();
      out.add(_Solid(path, depth / 4, Color.lerp(
            const Color(0xFF8AA0B8),
            const Color(0xFFD5E2EE),
            shade.clamp(0.0, 1.0),
          )!));
    }
    return out;
  }

  List<_Solid> _fitting(PipeSceneFitting fitting, Size size) {
    final color = switch (fitting.kind) {
      PipeSceneFittingKind.elbow => const Color(0xFFE0A100),
      PipeSceneFittingKind.tee => const Color(0xFF00897B),
      PipeSceneFittingKind.olet => const Color(0xFF6A1B9A),
      PipeSceneFittingKind.valve => const Color(0xFFC62828),
      PipeSceneFittingKind.flange => const Color(0xFF455A64),
      PipeSceneFittingKind.reducer => const Color(0xFF5D4037),
      PipeSceneFittingKind.other => const Color(0xFF546E7A),
    };
    final projected = camera.project(fitting.at, size);
    if (projected == null) return const [];
    final r = fitting.kind == PipeSceneFittingKind.elbow ? 11.0 : 9.0;
    final path = Path()
      ..addOval(Rect.fromCircle(center: projected.screen, radius: r));
    return [_Solid(path, projected.depth - 1, color)];
  }

  void _drawLabels(Canvas canvas, Size size) {
    for (final run in scene.runs) {
      final mid = camera.project(run.mid, size);
      if (mid == null) continue;
      final cut = run.cutMm;
      final text = cut == null
          ? '${run.label}  ${run.directionLabel}  ISO ${run.lengthMm.toStringAsFixed(0)}'
          : '${run.label}  ${run.directionLabel}  ISO ${run.lengthMm.toStringAsFixed(0)}  CUT ${cut.toStringAsFixed(1)}';
      _chip(canvas, text, mid.screen);
    }
    for (final fitting in scene.fittings) {
      if (fitting.kind != PipeSceneFittingKind.elbow &&
          fitting.kind != PipeSceneFittingKind.tee) {
        continue;
      }
      final p = camera.project(fitting.at, size);
      if (p == null) continue;
      final angle = fitting.angleDeg;
      final text = angle == null || !angle.isFinite
          ? fitting.label
          : '${fitting.label} ${angle.toStringAsFixed(0)}°';
      _text(canvas, text, p.screen + const Offset(10, 8),
          brightness == Brightness.dark ? Colors.white : Colors.black87, 11);
    }
  }

  void _drawCompass(Canvas canvas, Size size) {
    final labels = scene.frame == PipeSceneFrame.geographic
        ? 'N  S  E  W  UP  DOWN'
        : 'I  II  III';
    _chip(canvas, labels, const Offset(12, 12), alignLeft: true);
  }

  ({PipeSceneVec u, PipeSceneVec v}) _basis(PipeSceneVec axis) {
    final helper = axis.z.abs() < 0.9 ? PipeSceneVec.up : PipeSceneVec.east;
    final u = PipeSceneVec(
      axis.y * helper.z - axis.z * helper.y,
      axis.z * helper.x - axis.x * helper.z,
      axis.x * helper.y - axis.y * helper.x,
    ).unit!;
    final v = PipeSceneVec(
      axis.y * u.z - axis.z * u.y,
      axis.z * u.x - axis.x * u.z,
      axis.x * u.y - axis.y * u.x,
    ).unit!;
    return (u: u, v: v);
  }

  void _chip(Canvas canvas, String text, Offset at, {bool alignLeft = false}) {
    final tp = TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(
          color: brightness == Brightness.dark ? Colors.white : Colors.black87,
          fontSize: 11,
          fontWeight: FontWeight.w700,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    final origin = alignLeft ? at : at - Offset(tp.width / 2, tp.height / 2);
    final rect = Rect.fromLTWH(
        origin.dx - 4, origin.dy - 2, tp.width + 8, tp.height + 4);
    canvas.drawRRect(
      RRect.fromRectAndRadius(rect, const Radius.circular(4)),
      Paint()
        ..color = (brightness == Brightness.dark ? Colors.black : Colors.white)
            .withValues(alpha: 0.82),
    );
    tp.paint(canvas, origin);
  }

  void _text(Canvas canvas, String text, Offset at, Color color, double size) {
    final tp = TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(color: color, fontSize: size, fontWeight: FontWeight.w800),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    tp.paint(canvas, at);
  }

  @override
  bool shouldRepaint(covariant _Iso3dPainter oldDelegate) =>
      oldDelegate.scene != scene ||
      oldDelegate.camera != camera ||
      oldDelegate.brightness != brightness;
}

class _Solid {
  _Solid(this.path, this.depth, this.color);
  final Path path;
  final double depth;
  final Color color;
}
