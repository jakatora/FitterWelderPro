/// Interactive offline 3D pipe preview: named views, orbit, zoom and pan.
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../domain/iso3d/elbow_arc.dart';
import '../domain/iso3d/orbit_camera.dart';
import '../domain/iso3d/pipe_scene.dart';
import '../i18n/app_language.dart';
import '../theme/app_theme.dart' show kWorkshopFontFamily;

/// Light workshop paper, or a dark CAD backdrop that makes stainless pop.
enum Iso3dSceneTheme { light, dark }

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
  Offset? _pointerDown;
  bool _moved = false;
  bool _showLabels = true;
  Iso3dHit? _selection;
  Iso3dSceneTheme? _sceneTheme;
  String? _spoolFilter;

  Iso3dSceneTheme _themeOf(BuildContext context) =>
      _sceneTheme ??
      (Theme.of(context).brightness == Brightness.dark
          ? Iso3dSceneTheme.dark
          : Iso3dSceneTheme.light);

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
      _selection = null;
      if (_spoolFilter != null &&
          !widget.scene.spoolIds.contains(_spoolFilter)) {
        _spoolFilter = null;
      }
    }
  }

  void resetView() => setState(() => _camera = OrbitCamera.fit(widget.scene));

  void showView(OrbitCameraPreset preset) => setState(
        () => _camera = OrbitCamera.oriented(widget.scene, preset),
      );

  void zoomBy(double factor) => setState(() {
        _camera = _camera.zoomBy(factor, sceneSpanMm: widget.scene.spanMm);
      });

  void _selectAt(Offset local, Size size) {
    final hit = hitTestIso3d(widget.scene, _camera, size, local);
    setState(() => _selection = hit);
  }

  @override
  Widget build(BuildContext context) {
    final scene = widget.scene;
    final theme = _themeOf(context);
    return Column(
      children: [
        _Iso3dSummaryBar(
          summary: scene.summaryFor(_spoolFilter),
          sceneTheme: theme,
        ),
        if (scene.hasSpoolSplit)
          _Iso3dSpoolFilter(
            spoolIds: scene.spoolIds,
            selected: _spoolFilter,
            sceneTheme: theme,
            onSelected: (id) => setState(() => _spoolFilter = id),
          ),
        Expanded(
          child: LayoutBuilder(
            builder: (context, constraints) {
              final size = Size(constraints.maxWidth, constraints.maxHeight);
              return GestureDetector(
                key: const Key('iso3d-canvas'),
                behavior: HitTestBehavior.opaque,
                onScaleStart: (details) {
                  _pinchStartDistance = _camera.distanceMm;
                  _lastFocal = details.focalPoint;
                  _pointerDown = details.localFocalPoint;
                  _moved = false;
                },
                onScaleUpdate: (details) {
                  final down = _pointerDown;
                  if (down != null &&
                      (details.localFocalPoint - down).distance > 8) {
                    _moved = true;
                  }
                  setState(() {
                    if (details.pointerCount >= 2 &&
                        _pinchStartDistance != null) {
                      _camera = _camera
                          .copyWith(distanceMm: _pinchStartDistance)
                          .zoomBy(details.scale, sceneSpanMm: scene.spanMm);
                      final last = _lastFocal;
                      if (last != null) {
                        _camera = _camera.panBy(details.focalPoint - last);
                      }
                    } else if (_moved) {
                      final last = _lastFocal;
                      if (last != null) {
                        final delta = details.focalPoint - last;
                        _camera = _camera.orbit(delta.dx, delta.dy);
                      }
                    }
                    _lastFocal = details.focalPoint;
                  });
                },
                onScaleEnd: (_) {
                  final down = _pointerDown;
                  if (!_moved && down != null) {
                    _selectAt(down, size);
                  }
                  _pointerDown = null;
                },
                child: CustomPaint(
                  painter: Iso3dPainter(
                    scene: scene,
                    camera: _camera,
                    sceneTheme: theme,
                    showLabels: _showLabels,
                    selectedRunId: _selection?.kind == Iso3dHitKind.run
                        ? _selection!.id
                        : null,
                    selectedFittingId: _selection?.kind == Iso3dHitKind.fitting
                        ? _selection!.id
                        : null,
                    highlightSpoolId: _spoolFilter,
                  ),
                  child: const SizedBox.expand(),
                ),
              );
            },
          ),
        ),
        if (_selection != null)
          _Iso3dSelectionCard(scene: scene, hit: _selection!),
        _Iso3dToolbar(
          labelsOn: _showLabels,
          sceneTheme: theme,
          preset: _camera.preset,
          onReset: resetView,
          onView: showView,
          onZoomIn: () => zoomBy(1.25),
          onZoomOut: () => zoomBy(0.8),
          onToggleLabels: () => setState(() => _showLabels = !_showLabels),
          onToggleTheme: () => setState(() {
            _sceneTheme = theme == Iso3dSceneTheme.dark
                ? Iso3dSceneTheme.light
                : Iso3dSceneTheme.dark;
          }),
        ),
      ],
    );
  }
}

enum Iso3dHitKind { run, fitting }

class Iso3dHit {
  const Iso3dHit.run(this.id) : kind = Iso3dHitKind.run;
  const Iso3dHit.fitting(this.id) : kind = Iso3dHitKind.fitting;

  final Iso3dHitKind kind;
  final String id;
}

/// Nearest projected pipe or fitting under [tap]. Empty background returns null.
Iso3dHit? hitTestIso3d(
  PipeScene scene,
  OrbitCamera camera,
  Size size,
  Offset tap, {
  double thresholdPx = 28,
}) {
  Iso3dHit? best;
  var bestDist = thresholdPx;
  var bestDepth = double.infinity;

  void consider(Iso3dHit hit, double dist, double depth) {
    if (dist > thresholdPx) return;
    final closer = dist + 0.4 < bestDist;
    final same = (dist - bestDist).abs() <= 0.4 && depth < bestDepth;
    if (!closer && !same && best != null) return;
    best = hit;
    bestDist = dist;
    bestDepth = depth;
  }

  for (final fitting in scene.fittings) {
    final projected = camera.project(fitting.at, size);
    if (projected == null) continue;
    consider(
      Iso3dHit.fitting(fitting.id),
      (projected.screen - tap).distance,
      projected.depth - 8,
    );
  }
  for (final run in scene.runs) {
    final a = camera.project(run.start, size);
    final b = camera.project(run.end, size);
    if (a == null || b == null) continue;
    final dist = _distanceToSegment(tap, a.screen, b.screen);
    consider(
      Iso3dHit.run(run.id),
      dist,
      (a.depth + b.depth) / 2,
    );
  }
  return best;
}

double _distanceToSegment(Offset p, Offset a, Offset b) {
  final ab = b - a;
  final len2 = ab.dx * ab.dx + ab.dy * ab.dy;
  if (len2 < 1e-6) return (p - a).distance;
  final t = (((p - a).dx * ab.dx + (p - a).dy * ab.dy) / len2).clamp(0.0, 1.0);
  final foot = a + ab * t;
  return (p - foot).distance;
}

class _Iso3dSelectionCard extends StatelessWidget {
  const _Iso3dSelectionCard({required this.scene, required this.hit});

  final PipeScene scene;
  final Iso3dHit hit;

  @override
  Widget build(BuildContext context) {
    String tr(String pl, String en) => context.tr(pl: pl, en: en);
    final lines = <String>[];
    if (hit.kind == Iso3dHitKind.run) {
      PipeSceneRun? run;
      for (final candidate in scene.runs) {
        if (candidate.id == hit.id) run = candidate;
      }
      if (run == null) return const SizedBox.shrink();
      lines.add('${tr('Odcinek', 'Run')} ${run.label}');
      lines.add('${tr('Oś', 'Axis')} ${run.directionLabel}');
      if (run.dn != null) lines.add('DN ${run.dn}');
      lines.add('ISO ${run.lengthMm.toStringAsFixed(0)} mm');
      if (run.cutMm != null) {
        lines.add('CUT ${run.cutMm!.toStringAsFixed(1)} mm');
      }
    } else {
      PipeSceneFitting? fitting;
      for (final candidate in scene.fittings) {
        if (candidate.id == hit.id) fitting = candidate;
      }
      if (fitting == null) return const SizedBox.shrink();
      lines.add(fittingKindLabel(fitting.kind));
      if (fitting.dn != null) lines.add('DN ${fitting.dn}');
      if (fitting.label.isNotEmpty) lines.add(fitting.label);
    }
    return Material(
      key: const Key('iso3d-selection'),
      color: Theme.of(context).colorScheme.surfaceContainerHighest,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
        child: Text(
          lines.join('  ·  '),
          style: Theme.of(context).textTheme.bodyMedium,
        ),
      ),
    );
  }
}

String _fmtMm(double mm) {
  if (!mm.isFinite) return '—';
  final rounded = mm.roundToDouble();
  return (mm - rounded).abs() < 0.05
      ? rounded.toStringAsFixed(0)
      : mm.toStringAsFixed(1);
}

class _Iso3dSummaryBar extends StatelessWidget {
  const _Iso3dSummaryBar({required this.summary, required this.sceneTheme});

  final PipeSceneSummary summary;
  final Iso3dSceneTheme sceneTheme;

  @override
  Widget build(BuildContext context) {
    String tr(String pl, String en) => context.tr(pl: pl, en: en);
    final dark = sceneTheme == Iso3dSceneTheme.dark;
    final cut = summary.cutTotalMm;
    final chips = <String>[
      if (summary.spoolId != null) summary.spoolId!,
      '${summary.runCount} ${tr('odc.', 'runs')}',
      'ISO ${_fmtMm(summary.isoTotalMm)} mm',
      cut == null ? 'CUT —' : 'CUT ${_fmtMm(cut)} mm',
      '${summary.fittingCount} ${tr('kszt.', 'fit.')}',
      if (summary.shopWeldCount > 0 || summary.fieldWeldCount > 0) ...[
        'BW ${summary.shopWeldCount}',
        'FW ${summary.fieldWeldCount}',
      ] else
        '${summary.weldCount} ${tr('spoin', 'welds')}',
    ];
    return Material(
      key: const Key('iso3d-summary'),
      color: dark ? const Color(0xFF12181C) : const Color(0xFFF3F0EA),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(10, 6, 10, 6),
        child: Wrap(
          spacing: 6,
          runSpacing: 4,
          children: [
            for (final chip in chips)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color:
                      dark ? const Color(0xFF1C262C) : const Color(0xFFFFFFFF),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: dark
                        ? const Color(0xFF3D4C56)
                        : const Color(0xFFD2CBC0),
                  ),
                ),
                child: Text(
                  chip,
                  style: TextStyle(
                    fontFamily: kWorkshopFontFamily,
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: dark
                        ? const Color(0xFFE6EEF2)
                        : const Color(0xFF1C2422),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _Iso3dSpoolFilter extends StatelessWidget {
  const _Iso3dSpoolFilter({
    required this.spoolIds,
    required this.selected,
    required this.sceneTheme,
    required this.onSelected,
  });

  final List<String> spoolIds;
  final String? selected;
  final Iso3dSceneTheme sceneTheme;
  final ValueChanged<String?> onSelected;

  @override
  Widget build(BuildContext context) {
    String tr(String pl, String en) => context.tr(pl: pl, en: en);
    final dark = sceneTheme == Iso3dSceneTheme.dark;
    return Material(
      key: const Key('iso3d-spool-filter'),
      color: dark ? const Color(0xFF12181C) : const Color(0xFFF3F0EA),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.fromLTRB(10, 0, 10, 6),
        child: Row(
          children: [
            Padding(
              padding: const EdgeInsets.only(right: 6),
              child: ChoiceChip(
                key: const Key('iso3d-spool-all'),
                label: Text(tr('Wszystkie', 'All')),
                selected: selected == null,
                onSelected: (_) => onSelected(null),
              ),
            ),
            for (final id in spoolIds)
              Padding(
                padding: const EdgeInsets.only(right: 6),
                child: ChoiceChip(
                  key: Key('iso3d-spool-$id'),
                  label: Text(id),
                  selected: selected == id,
                  onSelected: (_) => onSelected(id),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _Iso3dToolbar extends StatelessWidget {
  const _Iso3dToolbar({
    required this.labelsOn,
    required this.sceneTheme,
    required this.preset,
    required this.onReset,
    required this.onView,
    required this.onZoomIn,
    required this.onZoomOut,
    required this.onToggleLabels,
    required this.onToggleTheme,
  });

  final bool labelsOn;
  final Iso3dSceneTheme sceneTheme;
  final OrbitCameraPreset preset;
  final VoidCallback onReset,
      onZoomIn,
      onZoomOut,
      onToggleLabels,
      onToggleTheme;
  final ValueChanged<OrbitCameraPreset> onView;

  @override
  Widget build(BuildContext context) {
    String tr(String pl, String en) => context.tr(pl: pl, en: en);
    Widget viewChip({
      required Key key,
      required OrbitCameraPreset value,
      required String label,
    }) {
      return FilterChip(
        key: key,
        selected: preset == value,
        label: Text(label),
        onSelected: (_) => onView(value),
        visualDensity: VisualDensity.compact,
      );
    }

    return Material(
      color: Theme.of(context).colorScheme.surface,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(8, 4, 8, 8),
        child: Wrap(
          spacing: 8,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            OutlinedButton.icon(
              key: const Key('iso3d-reset'),
              onPressed: onReset,
              icon: const Icon(Icons.center_focus_strong),
              label: Text(tr('Reset widoku', 'Reset view')),
            ),
            viewChip(
              key: const Key('iso3d-view-iso'),
              value: OrbitCameraPreset.isometric,
              label: tr('ISO 30°', 'ISO 30°'),
            ),
            viewChip(
              key: const Key('iso3d-view-plan'),
              value: OrbitCameraPreset.plan,
              label: tr('Góra (Plan)', 'Top (Plan)'),
            ),
            viewChip(
              key: const Key('iso3d-view-front'),
              value: OrbitCameraPreset.front,
              label: tr('Przód', 'Front'),
            ),
            viewChip(
              key: const Key('iso3d-view-side'),
              value: OrbitCameraPreset.side,
              label: tr('Bok', 'Side'),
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
            FilterChip(
              key: const Key('iso3d-labels'),
              selected: labelsOn,
              label: Text(labelsOn
                  ? tr('Etykiety wł.', 'Labels on')
                  : tr('Etykiety wył.', 'Labels off')),
              onSelected: (_) => onToggleLabels(),
            ),
            FilterChip(
              key: const Key('iso3d-theme'),
              selected: sceneTheme == Iso3dSceneTheme.dark,
              label: Text(sceneTheme == Iso3dSceneTheme.dark
                  ? tr('Ciemne tło', 'Dark backdrop')
                  : tr('Jasne tło', 'Light backdrop')),
              onSelected: (_) => onToggleTheme(),
            ),
          ],
        ),
      ),
    );
  }
}

/// Public so widget tests and screenshot renders can paint the same view.
class Iso3dPainter extends CustomPainter {
  Iso3dPainter({
    required this.scene,
    required this.camera,
    Iso3dSceneTheme? sceneTheme,
    Brightness? brightness,
    this.showLabels = true,
    this.selectedRunId,
    this.selectedFittingId,
    this.highlightSpoolId,
  }) : sceneTheme = sceneTheme ??
            (brightness == Brightness.dark
                ? Iso3dSceneTheme.dark
                : Iso3dSceneTheme.light);

  final PipeScene scene;
  final OrbitCamera camera;
  final Iso3dSceneTheme sceneTheme;
  final bool showLabels;
  final String? selectedRunId;
  final String? selectedFittingId;
  final String? highlightSpoolId;
  bool _dimmed = false;

  bool _runDimmed(PipeSceneRun run) =>
      highlightSpoolId != null && run.spoolId != highlightSpoolId;

  bool _fittingDimmed(PipeSceneFitting fitting) =>
      highlightSpoolId != null && !fitting.belongsToSpool(highlightSpoolId!);

  Brightness get brightness =>
      sceneTheme == Iso3dSceneTheme.dark ? Brightness.dark : Brightness.light;

  static const _sides = 16;

  @override
  void paint(Canvas canvas, Size size) {
    _paintBackground(canvas, size);
    if (scene.isEmpty) {
      _label(
          canvas, 'Brak geometrii 3D', Offset(size.width / 2, size.height / 2),
          center: true);
      return;
    }

    final arcs = elbowArcsForScene(scene);
    _paintGroundShadow(canvas, size);
    _drawAxes(canvas, size);

    final solids = <_Facet>[];
    for (final run in scene.runs) {
      final span = trimmedRun(run, arcs);
      final selected = run.id == selectedRunId;
      _dimmed = _runDimmed(run);
      solids.addAll(_tube(span.start, span.end, run.odMm, size,
          slices: 8, selected: selected));
      if (!_joined(run.start, run, arcs) && !_shared(run.start, run)) {
        solids.addAll(_openEnd(run.start, run.delta * -1, run.odMm, size));
      }
      if (!_joined(run.end, run, arcs) && !_shared(run.end, run)) {
        solids.addAll(_openEnd(run.end, run.delta, run.odMm, size));
      }
    }
    for (final arc in arcs) {
      PipeSceneRun? runIn, runOut;
      for (final run in scene.runs) {
        if (run.id == arc.runInId) runIn = run;
        if (run.id == arc.runOutId) runOut = run;
      }
      _dimmed = highlightSpoolId != null &&
          (runIn == null || _runDimmed(runIn)) &&
          (runOut == null || _runDimmed(runOut));
      solids.addAll(_elbow(arc, size));
      solids.addAll(_weld(arc.tangentIn, arc.incoming, arc.odMm, size));
      solids.addAll(_weld(arc.tangentOut, arc.outgoing, arc.odMm, size));
    }
    for (final fitting in scene.fittings) {
      _dimmed = _fittingDimmed(fitting);
      solids.addAll(_fittingSolid(
        fitting,
        size,
        selected: fitting.id == selectedFittingId,
      ));
    }
    _dimmed = false;
    solids.sort((a, b) => b.depth.compareTo(a.depth));
    for (final facet in solids) {
      canvas.drawPath(facet.path, Paint()..color = facet.color);
    }
    if (showLabels) _drawLabels(canvas, size, arcs);
    _drawSpoolMarks(canvas, size);
    _drawCompass(canvas, size);
  }

  void _paintBackground(Canvas canvas, Size size) {
    final dark = sceneTheme == Iso3dSceneTheme.dark;
    final rect = Offset.zero & size;
    canvas.drawRect(
      rect,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: dark
              ? const [Color(0xFF1B242C), Color(0xFF0B1014)]
              : const [Color(0xFFF7F5F1), Color(0xFFE4E0D8)],
        ).createShader(rect),
    );
    final grid = Paint()
      ..color = (dark ? const Color(0xFF8FB4C4) : const Color(0xFF8A8478))
          .withValues(alpha: dark ? 0.10 : 0.10)
      ..strokeWidth = 1;
    const step = 28.0;
    for (var x = 0.0; x < size.width; x += step) {
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), grid);
    }
    for (var y = 0.0; y < size.height; y += step) {
      canvas.drawLine(Offset(0, y), Offset(size.width, y), grid);
    }
    if (dark) {
      final major = Paint()
        ..color = const Color(0xFF8FB4C4).withValues(alpha: 0.16)
        ..strokeWidth = 1;
      const majorStep = 112.0;
      for (var x = 0.0; x < size.width; x += majorStep) {
        canvas.drawLine(Offset(x, 0), Offset(x, size.height), major);
      }
      for (var y = 0.0; y < size.height; y += majorStep) {
        canvas.drawLine(Offset(0, y), Offset(size.width, y), major);
      }
    }
  }

  void _paintGroundShadow(Canvas canvas, Size size) {
    final b = scene.bounds;
    final z = b.min.z - scene.spanMm * 0.02;
    final corners = [
      PipeSceneVec(b.min.x, b.min.y, z),
      PipeSceneVec(b.max.x, b.min.y, z),
      PipeSceneVec(b.max.x, b.max.y, z),
      PipeSceneVec(b.min.x, b.max.y, z),
    ];
    final pts = <Offset>[];
    for (final c in corners) {
      final p = camera.project(c, size);
      if (p == null) return;
      pts.add(p.screen);
    }
    canvas.drawPath(
      Path()..addPolygon(pts, true),
      Paint()
        ..color = Colors.black
            .withValues(alpha: brightness == Brightness.dark ? 0.28 : 0.08)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 16),
    );
  }

  void _drawAxes(Canvas canvas, Size size) {
    // Screen-space triad in the corner: same projected directions as the
    // route, without drawing through the pipe.
    final origin = camera.project(scene.centre, size);
    if (origin == null) return;
    final axes = scene.frame == PipeSceneFrame.geographic
        ? const [
            (PipeSceneVec.east, 'E', Color(0xFFB23A3A)),
            (PipeSceneVec.north, 'N', Color(0xFF2E7D32)),
            (PipeSceneVec.up, 'UP', Color(0xFF1565C0)),
          ]
        : const [
            (PipeSceneVec.east, '+I', Color(0xFFB23A3A)),
            (PipeSceneVec.north, '+II', Color(0xFF2E7D32)),
            (PipeSceneVec.up, '+III', Color(0xFF1565C0)),
          ];
    final anchor = Offset(42, size.height - 36);
    for (final (dir, label, color) in axes) {
      final tip = camera.project(scene.centre + dir * scene.spanMm * 0.2, size);
      if (tip == null) continue;
      final delta = tip.screen - origin.screen;
      final len = delta.distance;
      if (len < 1) continue;
      final end = anchor + delta / len * 28;
      canvas.drawLine(
          anchor,
          end,
          Paint()
            ..color = color
            ..strokeWidth = 1.8);
      _label(canvas, label, end + const Offset(3, -8), color: color);
    }
  }

  bool _shared(PipeSceneVec point, PipeSceneRun self) {
    var n = 0;
    for (final run in scene.runs) {
      if ((run.start - point).length < 0.8 || (run.end - point).length < 0.8) {
        n++;
      }
    }
    return n > 1;
  }

  bool _joined(PipeSceneVec point, PipeSceneRun run, List<ElbowArc> arcs) {
    for (final arc in arcs) {
      if (arc.runInId != run.id && arc.runOutId != run.id) continue;
      if ((arc.corner - point).length < 0.8) return true;
    }
    return false;
  }

  List<_Facet> _tube(
    PipeSceneVec start,
    PipeSceneVec end,
    double odMm,
    Size size, {
    required int slices,
    bool selected = false,
  }) {
    final delta = end - start;
    final axis = delta.unit;
    if (axis == null || delta.length < 0.4) return const [];
    final radius = math.max(6.0, odMm / 2);
    final basis = _basis(axis);
    final out = <_Facet>[];
    for (var s = 0; s < slices; s++) {
      final a = start + delta * (s / slices);
      final b = start + delta * ((s + 1) / slices);
      out.addAll(_ringPair(a, b, basis, radius, size, selected: selected));
    }
    return out;
  }

  List<_Facet> _elbow(ElbowArc arc, Size size) {
    final pts = arc.sample(steps: 22);
    final out = <_Facet>[];
    final radius = math.max(6.0, arc.odMm / 2);
    for (var i = 0; i < pts.length - 1; i++) {
      final axis = (pts[i + 1] - pts[i]).unit;
      if (axis == null) continue;
      out.addAll(_ringPair(pts[i], pts[i + 1], _basis(axis), radius, size));
    }
    return out;
  }

  List<_Facet> _ringPair(
    PipeSceneVec a,
    PipeSceneVec b,
    ({PipeSceneVec u, PipeSceneVec v}) basis,
    double radius,
    Size size, {
    bool selected = false,
  }) {
    final out = <_Facet>[];
    for (var i = 0; i < _sides; i++) {
      final j = (i + 1) % _sides;
      final a0 = _ringPoint(a, basis, radius, i);
      final a1 = _ringPoint(a, basis, radius, j);
      final b1 = _ringPoint(b, basis, radius, j);
      final b0 = _ringPoint(b, basis, radius, i);
      final facet = _projectQuad(a0, a1, b1, b0, size);
      if (facet == null) continue;
      final normal = ((a0 + a1) * 0.5 - a).unit ?? basis.u;
      out.add(_Facet(facet.path, facet.depth, _paintSteel(normal, selected)));
    }
    return out;
  }

  PipeSceneVec _ringPoint(
    PipeSceneVec center,
    ({PipeSceneVec u, PipeSceneVec v}) basis,
    double radius,
    int i,
  ) {
    final ang = i * 2 * math.pi / _sides;
    return center +
        basis.u * (radius * math.cos(ang)) +
        basis.v * (radius * math.sin(ang));
  }

  List<_Facet> _weld(
      PipeSceneVec at, PipeSceneVec axis, double odMm, Size size) {
    final dir = axis.unit;
    if (dir == null) return const [];
    final pipeR = math.max(6.0, odMm / 2);
    final basis = _basis(dir);
    final dark = sceneTheme == Iso3dSceneTheme.dark;
    final out = <_Facet>[];

    void band(double radius, double halfWidth, Color Function(int i) color) {
      final a = at - dir * halfWidth;
      final b = at + dir * halfWidth;
      for (var i = 0; i < _sides; i++) {
        final j = (i + 1) % _sides;
        final facet = _projectQuad(
          _ringPoint(a, basis, radius, i),
          _ringPoint(a, basis, radius, j),
          _ringPoint(b, basis, radius, j),
          _ringPoint(b, basis, radius, i),
          size,
        );
        if (facet == null) continue;
        out.add(_Facet(facet.path, facet.depth - 0.55, color(i)));
      }
    }

    Color bead(int i, {required bool crown}) {
      final ang = i * 2 * math.pi / _sides;
      final shade =
          (0.42 + 0.58 * (0.5 + 0.5 * math.cos(ang - 0.7))).clamp(0.0, 1.0);
      if (crown) {
        return Color.lerp(
          dark ? const Color(0xFF9AA8B0) : const Color(0xFF8A97A0),
          dark ? const Color(0xFFF4F8FB) : const Color(0xFFF2F6F8),
          shade,
        )!;
      }
      return Color.lerp(
        dark ? const Color(0xFF3E4A52) : const Color(0xFF5C6A72),
        dark ? const Color(0xFFC5D0D6) : const Color(0xFFD5DEE4),
        shade * 0.7,
      )!;
    }

    // Darker weld toe plus a brighter TIG crown so the ring reads on
    // both workshop paper and the CAD backdrop.
    band(pipeR * 1.02, 1.4, (i) => bead(i, crown: false));
    band(pipeR * 1.085, 2.8, (i) => bead(i, crown: true));
    return out;
  }

  List<_Facet> _openEnd(
    PipeSceneVec at,
    PipeSceneVec outward,
    double odMm,
    Size size,
  ) {
    final dir = outward.unit;
    if (dir == null) return const [];
    final outer = math.max(6.0, odMm / 2);
    final wall = math.max(2.0, odMm * 0.055);
    final inner = math.max(1.5, outer - wall);
    final basis = _basis(dir);
    final out = <_Facet>[];
    // Dark bore.
    final bore = <Offset>[];
    var depth = 0.0;
    for (var i = 0; i < _sides; i++) {
      final p = camera.project(_ringPoint(at, basis, inner, i), size);
      if (p == null) return const [];
      bore.add(p.screen);
      depth += p.depth;
    }
    out.add(_Facet(Path()..addPolygon(bore, true), depth / _sides,
        const Color(0xFF1C2428)));
    for (var i = 0; i < _sides; i++) {
      final j = (i + 1) % _sides;
      final facet = _projectQuad(
        _ringPoint(at, basis, inner, i),
        _ringPoint(at, basis, inner, j),
        _ringPoint(at, basis, outer, j),
        _ringPoint(at, basis, outer, i),
        size,
      );
      if (facet == null) continue;
      out.add(_Facet(facet.path, facet.depth - 0.2, const Color(0xFFD5DEE4)));
    }
    return out;
  }

  List<_Facet> _fittingSolid(
    PipeSceneFitting fitting,
    Size size, {
    bool selected = false,
  }) {
    final od = previewOdMm(fitting.dn);
    final axis =
        (fitting.incoming ?? PipeSceneVec.east).unit ?? PipeSceneVec.east;
    switch (fitting.kind) {
      case PipeSceneFittingKind.elbow:
        return const []; // drawn as a torus arc from the route
      case PipeSceneFittingKind.tee:
        return _tee(fitting, od, size, selected: selected);
      case PipeSceneFittingKind.flange:
        return _flange(fitting.at, axis, od, size, selected: selected);
      case PipeSceneFittingKind.blindFlange:
        return _blindFlange(fitting.at, axis, od, size, selected: selected);
      case PipeSceneFittingKind.reducer:
        return _reducer(fitting, od, size, selected: selected);
      case PipeSceneFittingKind.valve:
      case PipeSceneFittingKind.gateValve:
        return _gateValve(fitting, od, size, selected: selected);
      case PipeSceneFittingKind.ballValve:
        return _ballValve(fitting, od, size, selected: selected);
      case PipeSceneFittingKind.globeValve:
        return _globeValve(fitting, od, size, selected: selected);
      case PipeSceneFittingKind.butterflyValve:
        return _butterflyValve(fitting, od, size, selected: selected);
      case PipeSceneFittingKind.checkValve:
        return _checkValve(fitting, od, size, selected: selected);
      case PipeSceneFittingKind.support:
        return _support(fitting, od, size, selected: selected);
      case PipeSceneFittingKind.instrument:
        return _instrument(fitting, od, size, selected: selected);
      case PipeSceneFittingKind.spoolBreak:
        return _spoolBreak(fitting, od, size, selected: selected);
      case PipeSceneFittingKind.olet:
      case PipeSceneFittingKind.other:
        return _tube(
          fitting.at - axis * (od * 0.7),
          fitting.at + axis * (od * 0.7),
          od * 0.72,
          size,
          slices: 3,
          selected: selected,
        );
    }
  }

  List<_Facet> _tee(
    PipeSceneFitting fitting,
    double od,
    Size size, {
    bool selected = false,
  }) {
    final run =
        (fitting.incoming ?? PipeSceneVec.east).unit ?? PipeSceneVec.east;
    final branch = (fitting.branch ?? _basis(run).u).unit ?? PipeSceneVec.north;
    final half = od * 1.15;
    return [
      ..._tube(fitting.at - run * half, fitting.at + run * half, od, size,
          slices: 3, selected: selected),
      ..._tube(fitting.at, fitting.at + branch * half, od, size,
          slices: 3, selected: selected),
    ];
  }

  List<_Facet> _flange(
    PipeSceneVec at,
    PipeSceneVec axis,
    double od,
    Size size, {
    bool selected = false,
  }) {
    final dir = axis.unit ?? PipeSceneVec.east;
    final basis = _basis(dir);
    final outer = od * 0.95;
    final thick = math.max(8.0, od * 0.12);
    final a = at - dir * (thick / 2);
    final b = at + dir * (thick / 2);
    final out = _ringPair(a, b, basis, outer, size, selected: selected);
    for (var i = 0; i < 8; i++) {
      final ang = i * math.pi / 4;
      final bolt = at +
          basis.u * (outer * 0.72 * math.cos(ang)) +
          basis.v * (outer * 0.72 * math.sin(ang));
      out.addAll(_tube(bolt - dir * (thick * 0.55), bolt + dir * (thick * 0.55),
          od * 0.09, size,
          slices: 1, selected: selected));
    }
    return out;
  }

  List<_Facet> _blindFlange(
    PipeSceneVec at,
    PipeSceneVec axis,
    double od,
    Size size, {
    bool selected = false,
  }) {
    final dir = axis.unit ?? PipeSceneVec.east;
    final outer = od * 0.98;
    final thick = math.max(10.0, od * 0.16);
    return [
      ..._flange(at, dir, od, size, selected: selected),
      ..._disc(at + dir * (thick * 0.15), dir, outer * 0.62, size,
          selected: selected),
      ..._disc(at - dir * (thick * 0.15), dir * -1, outer * 0.62, size,
          selected: selected),
    ];
  }

  List<_Facet> _reducer(
    PipeSceneFitting fitting,
    double od,
    Size size, {
    bool selected = false,
  }) {
    final axis =
        (fitting.incoming ?? PipeSceneVec.east).unit ?? PipeSceneVec.east;
    final half = od * 1.1;
    final start = fitting.at - axis * half;
    final end = fitting.at + axis * half;
    final basis = _basis(axis);
    final out = <_Facet>[];
    final r0 = od / 2;
    final r1 = od * 0.36;
    for (var i = 0; i < _sides; i++) {
      final j = (i + 1) % _sides;
      final facet = _projectQuad(
        _ringPoint(start, basis, r0, i),
        _ringPoint(start, basis, r0, j),
        _ringPoint(end, basis, r1, j),
        _ringPoint(end, basis, r1, i),
        size,
      );
      if (facet == null) continue;
      final n = ((_ringPoint(start, basis, r0, i) - start).unit) ?? basis.u;
      out.add(_Facet(facet.path, facet.depth, _paintSteel(n, selected)));
    }
    return out;
  }

  PipeSceneVec _stemDir(PipeSceneVec axis) =>
      axis.z.abs() > 0.85 ? PipeSceneVec.east : PipeSceneVec.up;

  List<_Facet> _gateValve(
    PipeSceneFitting fitting,
    double od,
    Size size, {
    bool selected = false,
  }) {
    final axis =
        (fitting.incoming ?? PipeSceneVec.east).unit ?? PipeSceneVec.east;
    final stem = _stemDir(axis);
    final half = od * 0.85;
    final wheelAt = fitting.at + stem * (od * 1.55);
    return [
      ..._tube(
          fitting.at - axis * half, fitting.at + axis * half, od * 1.15, size,
          slices: 3, selected: selected),
      ..._flange(fitting.at - axis * half, axis, od, size, selected: selected),
      ..._flange(fitting.at + axis * half, axis, od, size, selected: selected),
      ..._tube(fitting.at, wheelAt, od * 0.22, size,
          slices: 2, selected: selected),
      ..._handwheel(wheelAt, stem, od * 0.78, size, selected: selected),
    ];
  }

  List<_Facet> _ballValve(
    PipeSceneFitting fitting,
    double od,
    Size size, {
    bool selected = false,
  }) {
    final axis =
        (fitting.incoming ?? PipeSceneVec.east).unit ?? PipeSceneVec.east;
    final side = _basis(axis).u;
    final half = od * 0.55;
    return [
      ..._tube(
          fitting.at - axis * half, fitting.at + axis * half, od * 1.22, size,
          slices: 3, selected: selected),
      ..._tube(fitting.at, fitting.at + side * (od * 0.35), od * 0.28, size,
          slices: 1, selected: selected),
      ..._tube(
        fitting.at + side * (od * 0.2),
        fitting.at + side * (od * 1.45),
        od * 0.16,
        size,
        slices: 2,
        selected: selected,
      ),
    ];
  }

  List<_Facet> _globeValve(
    PipeSceneFitting fitting,
    double od,
    Size size, {
    bool selected = false,
  }) {
    final axis =
        (fitting.incoming ?? PipeSceneVec.east).unit ?? PipeSceneVec.east;
    final stem = _stemDir(axis);
    final half = od * 0.7;
    final wheelAt = fitting.at + stem * (od * 1.45);
    return [
      ..._tube(
          fitting.at - axis * half, fitting.at + axis * half, od * 0.95, size,
          slices: 2, selected: selected),
      ..._sphere(fitting.at, od * 0.78, size, selected: selected),
      ..._flange(fitting.at - axis * half, axis, od, size, selected: selected),
      ..._flange(fitting.at + axis * half, axis, od, size, selected: selected),
      ..._tube(fitting.at + stem * (od * 0.4), wheelAt, od * 0.2, size,
          slices: 2, selected: selected),
      ..._handwheel(wheelAt, stem, od * 0.7, size, selected: selected),
    ];
  }

  List<_Facet> _butterflyValve(
    PipeSceneFitting fitting,
    double od,
    Size size, {
    bool selected = false,
  }) {
    final axis =
        (fitting.incoming ?? PipeSceneVec.east).unit ?? PipeSceneVec.east;
    final stem = _stemDir(axis);
    final half = od * 0.22;
    return [
      ..._tube(
          fitting.at - axis * half, fitting.at + axis * half, od * 1.35, size,
          slices: 1, selected: selected),
      ..._flange(fitting.at - axis * (half + od * 0.08), axis, od, size,
          selected: selected),
      ..._flange(fitting.at + axis * (half + od * 0.08), axis, od, size,
          selected: selected),
      ..._tube(fitting.at, fitting.at + stem * (od * 0.7), od * 0.18, size,
          slices: 1, selected: selected),
      ..._tube(
        fitting.at + stem * (od * 0.55),
        fitting.at + stem * (od * 0.55) + _basis(axis).u * (od * 0.7),
        od * 0.14,
        size,
        slices: 1,
        selected: selected,
      ),
    ];
  }

  List<_Facet> _checkValve(
    PipeSceneFitting fitting,
    double od,
    Size size, {
    bool selected = false,
  }) {
    final axis =
        (fitting.incoming ?? PipeSceneVec.east).unit ?? PipeSceneVec.east;
    final half = od * 0.8;
    final tip = fitting.at + axis * (od * 0.35);
    return [
      ..._tube(
          fitting.at - axis * half, fitting.at + axis * half, od * 1.18, size,
          slices: 3, selected: selected),
      ..._flange(fitting.at - axis * half, axis, od, size, selected: selected),
      ..._flange(fitting.at + axis * half, axis, od, size, selected: selected),
      ..._tube(fitting.at - axis * (od * 0.15), tip, od * 0.42, size,
          slices: 2, selected: selected),
      ..._disc(tip, axis, od * 0.22, size, selected: selected),
    ];
  }

  List<_Facet> _support(
    PipeSceneFitting fitting,
    double od,
    Size size, {
    bool selected = false,
  }) {
    final axis =
        (fitting.incoming ?? PipeSceneVec.east).unit ?? PipeSceneVec.east;
    final down =
        axis.z.abs() > 0.85 ? PipeSceneVec.east * -1 : PipeSceneVec.up * -1;
    final saddle = fitting.at + down * (od * 0.15);
    final foot = fitting.at + down * (od * 2.8);
    return [
      ..._tube(fitting.at - axis * (od * 0.28), fitting.at + axis * (od * 0.28),
          od * 1.18, size,
          slices: 2, selected: selected),
      ..._tube(saddle, foot, od * 0.28, size, slices: 2, selected: selected),
      ..._disc(foot, down, od * 0.85, size, selected: selected),
    ];
  }

  List<_Facet> _instrument(
    PipeSceneFitting fitting,
    double od,
    Size size, {
    bool selected = false,
  }) {
    final axis =
        (fitting.incoming ?? PipeSceneVec.east).unit ?? PipeSceneVec.east;
    final stem = _stemDir(axis);
    final dial = fitting.at + stem * (od * 1.7);
    return [
      ..._tube(fitting.at, dial, od * 0.2, size, slices: 2, selected: selected),
      ..._disc(dial, stem, od * 0.72, size, selected: selected),
      ..._tube(
          dial - stem * (od * 0.08), dial + stem * (od * 0.08), od * 1.35, size,
          slices: 1, selected: selected),
    ];
  }

  List<_Facet> _spoolBreak(
    PipeSceneFitting fitting,
    double od,
    Size size, {
    bool selected = false,
  }) {
    final axis =
        (fitting.incoming ?? PipeSceneVec.east).unit ?? PipeSceneVec.east;
    return _tube(
      fitting.at - axis * 7,
      fitting.at + axis * 7,
      od * 1.28,
      size,
      slices: 1,
      selected: selected,
    );
  }

  List<_Facet> _handwheel(
    PipeSceneVec at,
    PipeSceneVec axis,
    double radius,
    Size size, {
    bool selected = false,
  }) {
    final dir = axis.unit ?? PipeSceneVec.up;
    final basis = _basis(dir);
    final thick = math.max(4.0, radius * 0.10);
    final out = _ringPair(
      at - dir * thick,
      at + dir * thick,
      basis,
      radius,
      size,
      selected: selected,
    );
    const spokes = 4;
    for (var i = 0; i < spokes; i++) {
      final ang = i * 2 * math.pi / spokes;
      final rim = at +
          basis.u * (radius * math.cos(ang)) +
          basis.v * (radius * math.sin(ang));
      out.addAll(
          _tube(at, rim, radius * 0.10, size, slices: 1, selected: selected));
    }
    return out;
  }

  List<_Facet> _sphere(
    PipeSceneVec at,
    double radius,
    Size size, {
    bool selected = false,
  }) {
    final out = <_Facet>[];
    const bands = 6;
    for (var b = 0; b < bands; b++) {
      final z0 = -1 + 2 * b / bands;
      final z1 = -1 + 2 * (b + 1) / bands;
      final r0 = radius * math.sqrt(math.max(0, 1 - z0 * z0));
      final r1 = radius * math.sqrt(math.max(0, 1 - z1 * z1));
      final c0 = at + PipeSceneVec.up * (radius * z0);
      final c1 = at + PipeSceneVec.up * (radius * z1);
      final basis = _basis(PipeSceneVec.up);
      for (var i = 0; i < _sides; i++) {
        final j = (i + 1) % _sides;
        final facet = _projectQuad(
          _ringPoint(c0, basis, math.max(2, r0), i),
          _ringPoint(c0, basis, math.max(2, r0), j),
          _ringPoint(c1, basis, math.max(2, r1), j),
          _ringPoint(c1, basis, math.max(2, r1), i),
          size,
        );
        if (facet == null) continue;
        final n = ((_ringPoint(c0, basis, math.max(2, r0), i) - at).unit) ??
            PipeSceneVec.up;
        out.add(_Facet(facet.path, facet.depth, _paintSteel(n, selected)));
      }
    }
    return out;
  }

  List<_Facet> _disc(
    PipeSceneVec at,
    PipeSceneVec axis,
    double radius,
    Size size, {
    bool selected = false,
  }) {
    final dir = axis.unit ?? PipeSceneVec.east;
    final basis = _basis(dir);
    final pts = <Offset>[];
    var depth = 0.0;
    for (var i = 0; i < _sides; i++) {
      final p = camera.project(_ringPoint(at, basis, radius, i), size);
      if (p == null) return const [];
      pts.add(p.screen);
      depth += p.depth;
    }
    return [
      _Facet(
        Path()..addPolygon(pts, true),
        depth / _sides - 0.3,
        _paintSteel(dir, selected),
      ),
    ];
  }

  ({Path path, double depth})? _projectQuad(
    PipeSceneVec a,
    PipeSceneVec b,
    PipeSceneVec c,
    PipeSceneVec d,
    Size size,
  ) {
    final pts = <Offset>[];
    var depth = 0.0;
    for (final p in [a, b, c, d]) {
      final q = camera.project(p, size);
      if (q == null) return null;
      pts.add(q.screen);
      depth += q.depth;
    }
    return (path: Path()..addPolygon(pts, true), depth: depth / 4);
  }

  Color _paintSteel(PipeSceneVec normal, bool selected) {
    var steel = _steel(normal);
    if (selected) {
      steel = Color.lerp(steel, const Color(0xFF2F80ED), 0.42)!;
    } else if (highlightSpoolId != null && !_dimmed) {
      steel = Color.lerp(steel, const Color(0xFFC9842A), 0.28)!;
    }
    if (!_dimmed) return steel;
    final fade = sceneTheme == Iso3dSceneTheme.dark
        ? const Color(0xFF1B242C)
        : const Color(0xFFE4E0D8);
    return Color.lerp(steel, fade, 0.62)!;
  }

  Color _steel(PipeSceneVec normal) {
    final n = normal.unit ?? PipeSceneVec.up;
    const key = PipeSceneVec(-0.42, -0.18, 0.89);
    const fill = PipeSceneVec(0.55, 0.40, 0.22);
    final ndotl = n.dot(key).clamp(-1.0, 1.0);
    final ndotf = n.dot(fill).clamp(-1.0, 1.0);
    final view = camera.basis.forward;
    final half = (key + view).unit ?? key;
    final ndoth = n.dot(half).clamp(0.0, 1.0);
    final spec = math.pow(ndoth, 56).toDouble();
    final sheen = math.pow(ndoth, 10).toDouble();
    final rim =
        math.pow(1 - n.dot(view).abs().clamp(0.0, 1.0), 1.45).toDouble();
    final dark = sceneTheme == Iso3dSceneTheme.dark;
    final diffuse = (dark ? 0.12 : 0.18) +
        0.70 * ((ndotl + 1) / 2) +
        0.10 * ((ndotf + 1) / 2);
    final shade = diffuse.clamp(0.0, 1.0);
    final base = Color.lerp(
      dark ? const Color(0xFF3A474F) : const Color(0xFF4E5C66),
      dark ? const Color(0xFFD7E2E8) : const Color(0xFFD5DEE6),
      shade,
    )!;
    final metal = Color.lerp(base, const Color(0xFFF8FBFD), sheen * 0.28)!;
    final lit = Color.lerp(metal, const Color(0xFFFFFFFF), spec * 0.95)!;
    return Color.lerp(
      lit,
      dark ? const Color(0xFFE8F1F6) : const Color(0xFFEEF3F6),
      rim * (dark ? 0.55 : 0.42),
    )!;
  }

  void _drawLabels(Canvas canvas, Size size, List<ElbowArc> arcs) {
    final placed = <Rect>[
      const Rect.fromLTWH(8, 8, 168, 28),
    ];
    for (final run in scene.runs) {
      final a = camera.project(run.start, size);
      final b = camera.project(run.end, size);
      if (a == null || b == null) continue;
      placed.add(Rect.fromPoints(a.screen, b.screen).inflate(16));
    }
    for (final run in scene.runs) {
      final span = trimmedRun(run, arcs);
      final mid = (span.start + span.end) * 0.5;
      final anchor = camera.project(mid, size);
      final ahead = camera.project(mid + (span.end - span.start) * 0.08, size);
      if (anchor == null) continue;
      final cut = run.cutMm;
      final text = cut == null
          ? '${run.label}  ${run.directionLabel}  ISO ${run.lengthMm.toStringAsFixed(0)}'
          : '${run.label}  ${run.directionLabel}  ISO ${run.lengthMm.toStringAsFixed(0)}  CUT ${cut.toStringAsFixed(1)}';
      final tp = _painter(text, 11);
      var side = const Offset(0, -1);
      var along = const Offset(1, 0);
      if (ahead != null) {
        final dir = ahead.screen - anchor.screen;
        if (dir.distance > 1) {
          along = dir / dir.distance;
          side = Offset(-dir.dy, dir.dx) / dir.distance;
          if (side.dy > 0) side = -side;
        }
      }
      final chipW = tp.width + 10;
      final chipH = tp.height + 6;
      Rect? best;
      var bestCost = double.infinity;
      for (final dist in const [46.0, 68.0, 92.0, 118.0]) {
        for (final sign in const [1.0, -1.0]) {
          for (final slide in const [0.0, 28.0, -28.0, 56.0, -56.0]) {
            var origin = anchor.screen + side * (dist * sign) + along * slide;
            var rect =
                Rect.fromCenter(center: origin, width: chipW, height: chipH);
            final dx = rect.left < 4
                ? 4 - rect.left
                : rect.right > size.width - 4
                    ? size.width - 4 - rect.right
                    : 0.0;
            final dy = rect.top < 4
                ? 4 - rect.top
                : rect.bottom > size.height - 4
                    ? size.height - 4 - rect.bottom
                    : 0.0;
            if (dx != 0 || dy != 0) rect = rect.shift(Offset(dx, dy));
            var cost = (rect.center - anchor.screen).distance * 0.15;
            for (final box in placed) {
              final overlap = rect.inflate(4).intersect(box);
              if (!overlap.isEmpty) {
                cost += overlap.width * overlap.height;
              }
            }
            if (cost < bestCost) {
              bestCost = cost;
              best = rect;
              if (cost < 1) break;
            }
          }
          if (bestCost < 1) break;
        }
        if (bestCost < 1) break;
      }
      final rect = best!;
      placed.add(rect);
      canvas.drawLine(
        anchor.screen,
        rect.center,
        Paint()
          ..color = (sceneTheme == Iso3dSceneTheme.dark
              ? const Color(0xCCE6EEF2)
              : const Color(0xFF3E4A46))
          ..strokeWidth = 1,
      );
      canvas.drawRRect(
        RRect.fromRectAndRadius(rect, const Radius.circular(4)),
        Paint()
          ..color = (sceneTheme == Iso3dSceneTheme.dark
              ? const Color(0xF2141C22)
              : const Color(0xF2FFFFFF)),
      );
      canvas.drawRRect(
        RRect.fromRectAndRadius(rect, const Radius.circular(4)),
        Paint()
          ..color = (sceneTheme == Iso3dSceneTheme.dark
              ? const Color(0xFF7F97A3)
              : const Color(0xFF8A8478))
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1,
      );
      tp.paint(canvas, Offset(rect.left + 5, rect.top + 3));
    }
  }

  void _drawSpoolMarks(Canvas canvas, Size size) {
    for (final fitting in scene.fittings) {
      if (fitting.kind != PipeSceneFittingKind.spoolBreak) continue;
      final projected = camera.project(fitting.at, size);
      if (projected == null) continue;
      final text = fitting.label.isEmpty || fitting.label == 'spoolBreak'
          ? 'SP'
          : fitting.label;
      final tp = _painter(text, 11, color: const Color(0xFF8A3B12));
      final origin = projected.screen + const Offset(10, -18);
      final rect =
          Rect.fromLTWH(origin.dx, origin.dy, tp.width + 8, tp.height + 4);
      canvas.drawRRect(
        RRect.fromRectAndRadius(rect, const Radius.circular(3)),
        Paint()..color = const Color(0xF2FFF4E8),
      );
      tp.paint(canvas, origin + const Offset(4, 2));
    }
  }

  void _drawCompass(Canvas canvas, Size size) {
    final labels = scene.frame == PipeSceneFrame.geographic
        ? 'N  S  E  W  UP  DOWN'
        : 'I  II  III   ·   izometria 30°';
    final tp = _painter(labels, 11);
    final rect = Rect.fromLTWH(12, 12, tp.width + 10, tp.height + 6);
    canvas.drawRRect(
      RRect.fromRectAndRadius(rect, const Radius.circular(4)),
      Paint()
        ..color =
            (brightness == Brightness.dark ? Colors.black87 : Colors.white),
    );
    tp.paint(canvas, const Offset(17, 15));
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

  TextPainter _painter(String text, double size, {Color? color}) {
    return TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(
          fontFamily: kWorkshopFontFamily,
          color: color ??
              (brightness == Brightness.dark
                  ? Colors.white
                  : const Color(0xFF1C2422)),
          fontSize: size,
          fontWeight: FontWeight.w700,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
  }

  void _label(Canvas canvas, String text, Offset at,
      {Color? color, bool center = false}) {
    final tp = _painter(text, 12, color: color);
    tp.paint(canvas, center ? at - Offset(tp.width / 2, tp.height / 2) : at);
  }

  @override
  bool shouldRepaint(covariant Iso3dPainter oldDelegate) =>
      oldDelegate.scene != scene ||
      oldDelegate.camera != camera ||
      oldDelegate.sceneTheme != sceneTheme ||
      oldDelegate.showLabels != showLabels ||
      oldDelegate.selectedRunId != selectedRunId ||
      oldDelegate.selectedFittingId != selectedFittingId ||
      oldDelegate.highlightSpoolId != highlightSpoolId;
}

class _Facet {
  _Facet(this.path, this.depth, this.color);
  final Path path;
  final double depth;
  final Color color;
}
