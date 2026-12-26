/// Interactive offline 3D pipe preview: named views, orbit, zoom and pan.
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../domain/iso3d/elbow_arc.dart';
import 'account_session_popup.dart' show ownerBoundPopupBuilder;
import '../domain/iso3d/orbit_camera.dart';
import '../domain/iso3d/pipe_scene.dart';
import '../i18n/app_language.dart';
import '../theme/app_theme.dart' show kWorkshopFontFamily;

String _isoText(double mm) =>
    mm.toStringAsFixed(2).replaceFirst(RegExp(r'\.?0+$'), '');
String _cutText(double mm) {
  final text = mm.isFinite ? _isoText(mm) : '—';
  return text.contains('.') || text == '—' ? text : '$text.0';
}

/// Light workshop paper, or a dark CAD backdrop that makes stainless pop.
enum Iso3dSceneTheme { light, dark }

/// The caller resolves the picked source ID, never a displayed length or index.
typedef IsoRunAction = VoidCallback? Function(String runId);

class Iso3dPreview extends StatefulWidget {
  const Iso3dPreview({super.key, required this.scene, this.actionForRun, this.isoOnly = false});

  /// The scanner only previews ISO lengths. CUT is gated in the review.
  final bool isoOnly;

  final IsoRunAction? actionForRun;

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
  final _labelBounds = <String, Rect>{};
  Iso3dSceneTheme? _sceneTheme;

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
      // A checked measurement updates CUT in place. Keep the fitter's
      // viewpoint, zoom and selection if that same run still exists.
      if (widget.actionForRun != null && _selection?.kind == Iso3dHitKind.run &&
          widget.scene.runs.where((r) => r.id == _selection!.id).length == 1) {
        if (_focusedId == _selection!.id) {
          _focusRun(widget.scene.runs.singleWhere((r) => r.id == _focusedId));
          return;
        }
        final before = oldWidget.scene.spanMm;
        final scale = before > 0 ? widget.scene.spanMm / before : 1.0;
        _camera = _camera.copyWith(target: widget.scene.centre,
            distanceMm: _camera.distanceMm * scale);
      } else {
        _camera = OrbitCamera.fit(widget.scene);
        _selection = null;
        _focusedId = null;
      }
    }
  }

  String? _focusedId;

  // Keep the previous orientation unless this pipe is almost end-on.
  // Never move the underlying runs or replace their measured dimensions.
  void _focusRun(PipeSceneRun run) {
    final scene = widget.scene;
    final unit = run.delta.unit;
    if (unit == null) return;
    if (_camera.basis.forward.dot(unit).abs() > .92) {
      _camera = OrbitCamera.fit(scene);
      if (_camera.basis.forward.dot(unit).abs() > .92) {
        _camera = OrbitCamera.oriented(scene, OrbitCameraPreset.plan);
      }
    }
    _camera = _camera.copyWith(
      target: run.mid,
      distanceMm: _focusDistance(scene, run),
      pan: Offset.zero,
    );
    _focusedId = run.id;
    _selection = Iso3dHit.run(run.id);
  }

  double _focusDistance(PipeScene scene, PipeSceneRun run) =>
      math.min(scene.spanMm * 1.15,
          math.max(run.delta.length * 1.45, run.odMm * 5));

  OrbitCamera _zoom(OrbitCamera camera, double factor) {
    final scene = widget.scene;
    final target = _focusedId == null ? null :
        scene.runs.where((r) => r.id == _focusedId).firstOrNull;
    return camera.zoomBy(factor, sceneSpanMm: scene.spanMm,
        detailSpanMm: target == null ? null : _focusDistance(scene, target));
  }

  Future<void> _pickRun() async {
    final scene = widget.scene;
    final selected = _selection?.kind == Iso3dHitKind.run ? _selection!.id : null;
    final id = await showModalBottomSheet<String>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      constraints: const BoxConstraints(maxWidth: 560),
      builder: ownerBoundPopupBuilder(
          (context) => _RunPicker(scene: scene, selectedId: selected, isoOnly: widget.isoOnly)),
    );
    if (!mounted || id == null || !identical(scene, widget.scene)) return;
    final matches = scene.runs.where((run) => run.id == id);
    if (matches.length == 1) setState(() => _focusRun(matches.single));
  }

  void resetView() => setState(() {
    _camera = OrbitCamera.fit(widget.scene);
    _focusedId = null;
    _selection = null;
  });

  void showView(OrbitCameraPreset preset) => setState(() {
    _camera = OrbitCamera.oriented(widget.scene, preset);
    _focusedId = null;
  });

  void zoomBy(double factor) => setState(() {
        _camera = _zoom(_camera, factor);
      });

  void _selectAt(Offset local, Size size) {
    if (_showLabels) {
      for (final entry in _labelBounds.entries) {
        if (!entry.value.contains(local)) continue;
        final runs = widget.scene.runs.where((run) => run.id == entry.key);
        if (runs.length == 1) setState(() => _focusRun(runs.single));
        return;
      }
    }
    final hit = hitTestIso3d(widget.scene, _camera, size, local);
    setState(() => _selection = hit);
  }

  @override
  Widget build(BuildContext context) {
    final scene = widget.scene;
    final theme = _themeOf(context);
    final size = MediaQuery.sizeOf(context);
    final summary = _Iso3dSummaryBar(summary: scene.summary, sceneTheme: theme, isoOnly: widget.isoOnly);
    final textScale = (MediaQuery.textScalerOf(context).scale(14) / 14)
        .clamp(1.0, 1.65);
    return Column(
      children: [
        if (!_summaryInMenu(context))
          if (size.width < 380 && size.height < 630)
            SingleChildScrollView(scrollDirection: Axis.horizontal, child: summary)
          else
            summary,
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
                  _moved = details.pointerCount > 1;
                },
                onScaleUpdate: (details) {
                  final down = _pointerDown;
                  // Pinching around a stationary centre is still a zoom.
                  // Do not open the label beneath the fingers on release.
                  if (details.pointerCount > 1 || down != null &&
                      (details.localFocalPoint - down).distance > 8) {
                    _moved = true;
                  }
                  setState(() {
                    if (details.pointerCount >= 2 &&
                        _pinchStartDistance != null) {
                      _camera = _zoom(_camera.copyWith(
                          distanceMm: _pinchStartDistance), details.scale);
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
                // A scale can restart with one pointer as fingers lift.
                // Only a recognised tap should select a pipe or its label.
                onTapUp: (details) => _selectAt(details.localPosition, size),
                onScaleEnd: (_) => _pointerDown = null,
                child: ClipRect(
                    child: CustomPaint(
                  painter: Iso3dPainter(
                    scene: scene,
                    camera: _camera,
                    english: context.language == AppLanguage.en,
                    sceneTheme: theme,
                    showLabels: _showLabels,
                    labelBounds: _labelBounds,
                    selectedRunId: _selection?.kind == Iso3dHitKind.run
                        ? _selection!.id
                        : null,
                    selectedFittingId: _selection?.kind == Iso3dHitKind.fitting
                        ? _selection!.id
                        : null,
                  ),
                  child: const SizedBox.expand(),
                )),
              );
            },
          ),
        ),
        if (_selection != null)
          ConstrainedBox(
              constraints: BoxConstraints(
                  maxHeight: math.min(116, size.height * .20) * textScale),
              child: SingleChildScrollView(
                  key: ValueKey((_selection!.kind, _selection!.id)),
                  child: _Iso3dSelectionCard(
                      scene: scene, hit: _selection!,
                      onFocus: (run) => setState(() => _focusRun(run)),
                      onCheck: _selection!.kind == Iso3dHitKind.run
                          ? widget.actionForRun?.call(_selection!.id)
                          : null))),
        _Iso3dToolbar(
          isoOnly: widget.isoOnly,
          summary: scene.summary,
          labelsOn: _showLabels,
          sceneTheme: theme,
          preset: _camera.preset,
          onReset: resetView,
          onPickRun: scene.runs.isEmpty ? null : _pickRun,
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

bool _summaryInMenu(BuildContext context) {
  final height = MediaQuery.sizeOf(context).height;
  return height < 440 ||
      (height < 680 && MediaQuery.textScalerOf(context).scale(14) > 18);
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

  // A virtual centreline intersection may be well outside the visible
  // elbow, especially when zoomed in. Hit the actual arc and trimmed tube.
  final arcs = elbowArcsForScene(scene);
  final curved = <String>{};
  for (final arc in arcs) {
    final id = arc.fittingId;
    if (id == null) continue;
    curved.add(id);
    var last = camera.project(arc.tangentIn, size);
    for (final p in arc.sample(steps: 22).skip(1)) {
      final next = camera.project(p, size);
      if (last != null && next != null) {
        consider(Iso3dHit.fitting(id),
            _distanceToSegment(tap, last.screen, next.screen),
            (last.depth + next.depth) / 2 - 8);
      }
      last = next;
    }
  }
  for (final fitting in scene.fittings) {
    if (curved.contains(fitting.id)) continue;
    final projected = camera.project(fitting.at, size);
    if (projected == null) continue;
    var distance = (projected.screen - tap).distance;
    // The amber marker is painted above the pipes. Hit it first even if
    // a nearer pipe centreline coincides with the same screen position.
    if ((fitting.missingBody || scene.elbowIssues.containsKey(fitting.id)) && distance <= 10) {
      return Iso3dHit.fitting(fitting.id);
    }
    if (fitting.weldNeck case final neck?) {
      final weld = camera.project(neck.weld(fitting.at), size);
      if (weld != null) {
        distance = _distanceToSegment(tap, projected.screen, weld.screen);
      }
      // Orthographic projection of the circular face is an ellipse.
      final basis = camera.basis;
      final facing = neck.outward.dot(basis.forward);
      if (facing.abs() > .001) {
        final scale = math.min(size.width, size.height) * .78 * 1.15 /
            math.max(camera.distanceMm, 1);
        final d = tap - projected.screen;
        final v = (basis.right * d.dx - basis.up * d.dy) * (1 / scale);
        final radial = v - basis.forward * (v.dot(neck.outward) / facing);
        if (radial.length <= (neck.outline?.outer ?? neck.od * 1.95) / 2) {
          distance = 0;
        }
      }
    }
    if (fitting.tee case final tee?) {
      for (final offset in [
        tee.axis * tee.c,
        -tee.axis * tee.c,
        tee.branch * tee.m,
      ]) {
        final tip = camera.project(fitting.at + offset, size);
        if (tip == null) continue;
        distance = math.min(distance,
            _distanceToSegment(tap, projected.screen, tip.screen));
      }
    }
    if (fitting.reducer case final body?) {
      final reach = body.axis * body.half;
      final a = camera.project(fitting.at - reach, size);
      final b = camera.project(fitting.at + reach, size);
      if (a != null && b != null) {
        distance = _distanceToSegment(tap, a.screen, b.screen);
      }
    }
    consider(
      Iso3dHit.fitting(fitting.id),
      distance,
      projected.depth - 8,
    );
  }
  for (final run in scene.runs) {
    final span = trimmedRun(run, arcs);
    final a = camera.project(span.start, size);
    final b = camera.project(span.end, size);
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

// Preserve direction codes in the model and in exported data.
String _axisCaption(String code, bool english) => english
    ? code
    : code.replaceAll('DOWN', 'DÓŁ').replaceAll('UP', 'GÓRA');

String? _routeText(BuildContext context, PipeScene scene, PipeSceneRun run) {
  final route = run.route;
  if (route == null) {
    // A missing tag can also mean an edited fitting. Only name ends for
    // which we still have a unique connection and a unique reference.
    PipeSceneFitting? reference(String? node) {
      if (node == null || node.isEmpty) return null;
      final fitting = scene.fittings.where((f) => f.node == node).singleOrNull;
      if (fitting == null || fitting.scanRef.isEmpty ||
          scene.fittings.where((f) => f.scanRef == fitting.scanRef).length != 1) {
        return null;
      }
      return fitting;
    }

    String name(PipeSceneFitting fitting, {bool genitive = false}) {
      final english = context.language == AppLanguage.en;
      final type = genitive && !english
          ? switch (fitting.kind) {
              PipeSceneFittingKind.elbow => 'kolana',
              PipeSceneFittingKind.tee => 'trójnika',
              PipeSceneFittingKind.reducer => 'redukcji',
              _ => fittingKindLabel(fitting.kind),
            }
          : fittingKindLabel(fitting.kind, english: english);
      return '$type ${fitting.scanRef}';
    }

    final start = reference(run.readingStart), end = reference(run.readingEnd);
    if (start != null && end != null && start != end) {
      final a = name(start, genitive: true), b = name(end, genitive: true);
      return context.tr(pl: 'Od $a do $b', en: 'From $a to $b');
    }
    if (start != null) {
      return context.tr(pl: 'Początek · ${name(start)}', en: 'Start · ${name(start)}');
    }
    if (end != null) {
      return context.tr(pl: 'Koniec · ${name(end)}', en: 'End · ${name(end)}');
    }
    return null;
  }
  if (route.from == null && route.to == null) return null;
  String end(String? node) => node == null || node.isEmpty
      ? context.tr(pl: 'wolnego końca', en: 'open end') : node;
  final from = end(route.from), to = end(route.to);
  return context.tr(pl: 'Od $from do $to', en: 'From $from to $to');
}

class _Iso3dSelectionCard extends StatelessWidget {
  const _Iso3dSelectionCard({required this.scene, required this.hit,
      required this.onFocus, this.onCheck});

  final ValueChanged<PipeSceneRun> onFocus;

  final VoidCallback? onCheck;

  final PipeScene scene;
  final Iso3dHit hit;

  @override
  Widget build(BuildContext context) {
    String tr(String pl, String en) => context.tr(pl: pl, en: en);
    final lines = <String>[];
    String? bodyDimensions;
    VoidCallback? focusBranch;
    final elbowRuns = <PipeSceneRun>[];
    final largeText = MediaQuery.textScalerOf(context).scale(14) > 18;
    final narrow = MediaQuery.sizeOf(context).width < 380 || largeText;
    if (hit.kind == Iso3dHitKind.run) {
      PipeSceneRun? run;
      for (final candidate in scene.runs) {
        if (candidate.id == hit.id) run = candidate;
      }
      if (run == null) return const SizedBox.shrink();
      lines.add('${tr('Odcinek', 'Run')} ${run.label}');
      final axis = _axisCaption(run.routeDirectionLabel, context.language == AppLanguage.en);
      lines.add('${tr('Oś', 'Axis')} $axis');
      final iso = 'ISO ${_isoText(run.lengthMm)} mm';
      if (largeText && run.dn != null) {
        lines.add('$iso · DN${run.dn}');
      } else {
        if (run.dn != null) lines.add('DN ${run.dn}');
        lines.add(iso);
      }
      bodyDimensions = _routeText(context, scene, run);
      if (run.printConflict) {
        bodyDimensions = onCheck == null
            ? tr('Różne odczyty. Potwierdź wymiar ISO na rysunku.',
                'Conflicting readings. Verify the ISO dimension on the drawing.')
            : tr('Różne odczyty na rysunku.', 'Conflicting readings.');
      }
      if (run.cutMm != null) {
        lines.add('CUT ${_cutText(run.cutMm!)} mm');
      }
    } else {
      final fitting = scene.fittings.where((f) => f.id == hit.id).singleOrNull;
      if (fitting == null) return const SizedBox.shrink();
      lines.add(fittingKindLabel(fitting.kind,
          english: context.language == AppLanguage.en));
      final label = fitting.label == fitting.toolName ? '' : fitting.label.trim();
      final compact = label.toUpperCase().replaceAll(RegExp(r'\s+'), '');
      final dn = fitting.dn;
      final body = fitting.reducer;
      final tee = fitting.tee;
      final neck = fitting.weldNeck;
      if (neck != null) {
        lines[0] = tr('Kołnierz WN', 'Weld neck');
        lines.add('DN${neck.dn}');
        lines.add('Y ${_isoText(neck.length)} mm');
        final mark = neck.through
            ? tr('Do czoła', 'To gasket face')
            : tr('Do spoiny', 'To weld');
        bodyDimensions = neck.outline != null
            ? "$mark  ·  Cl. 150  ·  ${neck.holes} ${tr('otw.', 'holes')}"
            : "$mark  ·  ${tr('Obrys poglądowy', 'Schematic profile')}";
      } else if (fitting.checkFlange) {
        lines.add(tr('do sprawdzenia', 'needs review'));
        bodyDimensions = tr('Sprawdź typ, długość i koniec wymiaru.',
            'Check type, length and dimension stop.');
      } else if (tee != null) {
        if (tee.runDn != tee.branchDn) {
          lines[0] = tr('Trójnik redukcyjny', 'Reducing tee');
          lines.add('DN${tee.runDn} × DN${tee.branchDn}');
        } else {
          lines.add('DN${tee.runDn}');
        }
        bodyDimensions = [
          "${tr('Przelot', 'Run')} C ${_isoText(tee.c)} mm",
          "${tr('Odejście', 'Branch')} M ${_isoText(tee.m)} mm",
        ].join(narrow ? '\n' : '  ·  ');
      } else if (fitting.kind == PipeSceneFittingKind.tee) {
        lines.add(tr('do sprawdzenia', 'needs review'));
        bodyDimensions = tr('Sprawdź DN i końce wymiarów trzech rur.',
            'Check sizes and dimension stops on all three pipes.');
      } else if (body != null) {
        lines.add('DN${body.largeDn} × DN${body.smallDn}');
        if (label.isNotEmpty && !compact.startsWith('DN')) lines.add(label);
        bodyDimensions = 'H ${_isoText(body.length)} mm  ·  Ø ${_isoText(body.largeOd)} / ${_isoText(body.smallOd)} mm';
      } else {
        if (dn != null && !RegExp('DN$dn(?![0-9])').hasMatch(compact)) {
          lines.add('DN $dn');
        }
        if (label.isNotEmpty) lines.add(label);
      }
      // A scan uses its traversal. A copied sketch has independent node IDs.
      // Compare only within one graph, even if an ID looks like a run number.
      final imported = fitting.scanRef.isNotEmpty;
      final node = imported ? fitting.node ?? '' : fitting.id;
      bool enters(PipeSceneRun r) => node.isNotEmpty &&
          (imported ? r.readingEnd : r.route?.to) == node;
      bool leaves(PipeSceneRun r) => node.isNotEmpty &&
          (imported ? r.readingStart : r.route?.from) == node;
      final linked = scene.runs.where((r) => enters(r) || leaves(r)).toList();
      if (imported) lines[0] = '${lines[0]} ${fitting.scanRef}';
      if (fitting.kind == PipeSceneFittingKind.tee && linked.isNotEmpty) {
        if (!imported) lines[0] = '${lines[0]} ${fitting.id}';
        if (tee != null) {
          final branch = scene.runs.where((r) => r.id == tee.branchId).singleOrNull;
          if (branch != null && branch.delta.unit != null &&
              (enters(branch) || leaves(branch))) {
            lines.add(tr('Odcinek\u00a0${branch.label}', 'Run\u00a0${branch.label}'));
            focusBranch = () => onFocus(branch);
          }
        }
      }
      if (fitting.kind == PipeSceneFittingKind.elbow) {
        final angle = fitting.angleDeg;
        if (linked.isNotEmpty) {
          if (!imported) lines[0] = '${lines[0]} $node';
          final before = linked.where(enters).singleOrNull;
          final after = linked.where(leaves).singleOrNull;
          if (linked.length == 2 && before != null && after != null &&
              before.id != after.id && linked.every((r) =>
                  r.id.isNotEmpty && r.delta.unit != null &&
                  scene.runs.where((s) => s.id == r.id).length == 1)) {
            elbowRuns.addAll([before, after]);
          }
          // Collapse a duplicated generic angle while keeping custom labels.
          if (angle != null && (compact == 'LR${_isoText(angle)}DEG' ||
              compact == 'SR${_isoText(angle)}DEG')) {
            lines[lines.length - 1] = compact.substring(0, 2);
          }
        }
        if (scene.elbowIssues[fitting.id] case final message?) {
          bodyDimensions = message;
        } else if (fitting.elbowTakeoutMm case final mm?) {
          bodyDimensions = "${tr('Do osi', 'Centre-to-end')} ${_isoText(mm)} mm";
        }
        if (angle != null && !compact.contains('${_isoText(angle)}°')) {
          lines.add('${_isoText(angle)}°');
        }
        if (fitting.terminalRunId != null && fitting.outgoing != null) {
          final outlet = directionLabelOf(fitting.outgoing!, scene.frame);
          lines.add(tr('Wolny koniec ${_axisCaption(outlet, false)}', 'Free port $outlet'));
        }
      }
    }
    final splitAt = hit.kind == Iso3dHitKind.run && MediaQuery.sizeOf(context).width < 560
        ? lines.indexWhere((s) => s.startsWith('ISO '))
        : -1;
    final separator = largeText ? ' · ' : '  ·  ';
    final details = Text(
      [
        if (splitAt > 0) ...[
          lines.take(splitAt).join(separator),
          lines.skip(splitAt).join(largeText ? '\n' : separator),
        ] else
          lines.join(separator),
        if (bodyDimensions != null) bodyDimensions,
      ].join('\n'),
      style: Theme.of(context).textTheme.bodyMedium,
    );
    if (elbowRuns.isNotEmpty) {
      final theme = Theme.of(context);
      Widget choose(PipeSceneRun run) {
        final axis = _axisCaption(run.routeDirectionLabel,
            context.language == AppLanguage.en);
        return Expanded(
          child: Tooltip(
            message: tr('Przybliż odcinek ${run.label}', 'Zoom to run ${run.label}'),
            child: TextButton.icon(
              key: ValueKey('iso3d-elbow-${run.id}'),
              onPressed: () => onFocus(run),
              style: TextButton.styleFrom(
                backgroundColor: theme.colorScheme.surface,
                padding: const EdgeInsets.symmetric(horizontal: 6),
                minimumSize: const Size(0, 44),
              ),
              icon: const Icon(Icons.zoom_in, size: 18),
              label: Text('${run.label} · $axis'),
            ),
          ),
        );
      }
      return Material(
        key: const Key('iso3d-selection'),
        color: theme.colorScheme.surfaceContainerHighest,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 6, 12, 3),
          child: Column(mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start, children: [
            details,
            Row(children: [
              choose(elbowRuns.first),
              const SizedBox(width: 8),
              choose(elbowRuns.last),
            ]),
          ]),
        ),
      );
    }
    final action = focusBranch ?? onCheck;
    final caption = focusBranch != null
        ? (narrow ? tr('Przybliż', 'Zoom in') : tr('Pokaż odejście', 'Show branch'))
        : tr('Sprawdź ISO', 'Check ISO');
    return Material(
      key: const Key('iso3d-selection'),
      color: Theme.of(context).colorScheme.surfaceContainerHighest,
      child: action == null
          ? Padding(padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8), child: details)
          : InkWell(
              key: focusBranch == null ? const Key('iso3d-check-run') : const Key('iso3d-focus-branch'),
              onTap: action,
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 48),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                  child: Row(children: [
                    Expanded(child: details),
                    const SizedBox(width: 8),
                    Column(mainAxisSize: MainAxisSize.min, children: [
                      Icon(focusBranch == null ? Icons.image_search_outlined : Icons.zoom_in,
                          size: 20, semanticLabel: caption,
                          color: Theme.of(context).colorScheme.primary),
                      if (MediaQuery.sizeOf(context).width > 380 ||
                          MediaQuery.textScalerOf(context).scale(14) <= 18)
                        Text(caption,
                          style: Theme.of(context).textTheme.labelMedium?.copyWith(
                              color: Theme.of(context).colorScheme.primary)),
                    ]),
                  ]),
                ),
              ),
            ),
    );
  }
}

class _Iso3dSummaryBar extends StatelessWidget {
  const _Iso3dSummaryBar({required this.summary, required this.sceneTheme, required this.isoOnly});
  final bool isoOnly;

  final PipeSceneSummary summary;
  final Iso3dSceneTheme sceneTheme;

  @override
  Widget build(BuildContext context) {
    String tr(String pl, String en) => context.tr(pl: pl, en: en);
    final dark = sceneTheme == Iso3dSceneTheme.dark;
    final cut = summary.cutTotalMm;
    final compact = isoOnly && MediaQuery.sizeOf(context).width < 380;
    final chips = <String>[
      '${summary.runCount} ${tr('odc.', 'runs')}',
      if (summary.disputedRunCount > 0)
        tr('Sprawdź ISO (${summary.disputedRunCount})', 'Check ISO (${summary.disputedRunCount})')
      else if (summary.omittedRunCount > 0)
        'ISO ${summary.runCount}/${summary.sourceRunCount} · ${_isoText(summary.isoTotalMm)} mm'
      else
        'ISO ${_isoText(summary.isoTotalMm)} mm',
      if (cut == null) ...[
        if (!isoOnly) 'CUT —',
      ]
      else if (summary.cutKnownCount < summary.sourceRunCount)
        'CUT ${summary.cutKnownCount}/${summary.sourceRunCount} · ${_isoText(cut)} mm'
      else
        'CUT ${_isoText(cut)} mm',
      '${summary.fittingCount} ${tr('kszt.', 'fit.')}',
      if (compact && !summary.incompleteJoints)
        tr('Spoiny ≈ ${summary.weldCount}', 'Welds ≈ ${summary.weldCount}')
      else if (summary.incompleteJoints)
        tr('Spoiny (szac.) ${summary.weldCount} + ?', 'Est. welds ${summary.weldCount} + ?')
      else
        tr('Spoiny (szac.) ${summary.weldCount}', 'Est. welds ${summary.weldCount}'),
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
                padding: EdgeInsets.symmetric(horizontal: compact ? 5 : 8, vertical: 4),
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

class _RunPicker extends StatelessWidget {
  const _RunPicker({required this.scene, required this.selectedId, required this.isoOnly});
  final bool isoOnly;
  final PipeScene scene;
  final String? selectedId;

  @override
  Widget build(BuildContext context) {
    String tr(String pl, String en) => context.tr(pl: pl, en: en);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final seen = <String>{};
    final duplicates = {for (final run in scene.runs) if (!seen.add(run.id)) run.id};
    return SafeArea(
      top: false,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * .8),
        child: ListView.separated(
          key: const Key('iso3d-run-list'),
          shrinkWrap: true,
          padding: const EdgeInsets.symmetric(vertical: 8),
          itemCount: scene.runs.length + 1,
          separatorBuilder: (_, __) => const Divider(height: 1, indent: 16, endIndent: 16),
          itemBuilder: (context, index) {
            if (index == 0) {
              return Padding(
                padding: const EdgeInsets.only(left: 16, right: 4, bottom: 4),
                child: Row(children: [
                  Expanded(child: Text(tr('Pokaż odcinek w 3D', 'Show run in 3D'),
                      style: theme.textTheme.titleMedium)),
                  IconButton(onPressed: () => Navigator.pop(context),
                      tooltip: MaterialLocalizations.of(context).closeButtonTooltip,
                      icon: const Icon(Icons.close)),
                ]),
              );
            }
            final run = scene.runs[index - 1];
            final selected = run.id == selectedId;
            final axis = _axisCaption(run.routeDirectionLabel, context.language == AppLanguage.en);
            final dn = run.dn == null ? '' : ' · DN ${run.dn}';
            final enabled = !duplicates.contains(run.id) && run.delta.unit != null;
            final cut = run.cutMm;
            final ends = _routeText(context, scene, run);
            final values = [
              'ISO ${_isoText(run.lengthMm)} mm',
              if (!enabled)
                tr('Sprawdź odcinek', 'Check run')
              else if (run.printConflict)
                tr('Sprawdź ISO', 'Check ISO')
              else if (cut != null)
                'CUT ${_isoText(cut)} mm'
              else if (!isoOnly)
                'CUT —',
            ];
            return ListTile(
              key: !enabled ? null : ValueKey('iso3d-run-${run.id}'),
              enabled: enabled,
              selected: selected,
              selectedTileColor: colors.primaryContainer,
              selectedColor: colors.onPrimaryContainer,
              title: Text('${tr("Odcinek", "Run")} ${run.label} · $axis$dn',
                  style: theme.textTheme.titleSmall),
              subtitle: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (ends != null) Text(ends, style: const TextStyle(fontWeight: FontWeight.w600)),
                  Text(values.join(MediaQuery.textScalerOf(context).scale(14) > 18
                      ? '\n' : '   ·   ')),
                ],
              ),
              trailing: Icon(selected ? Icons.my_location : Icons.zoom_in),
              onTap: enabled ? () => Navigator.pop(context, run.id) : null,
            );
          },
        ),
      ),
    );
  }
}

class _Iso3dToolbar extends StatelessWidget {
  final VoidCallback? onPickRun;
  final PipeSceneSummary summary;
  final bool isoOnly;
  const _Iso3dToolbar({
    required this.isoOnly,
    required this.summary,
    required this.labelsOn,
    required this.sceneTheme,
    required this.preset,
    required this.onReset,
    required this.onPickRun,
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
    final size = MediaQuery.sizeOf(context);
    if (_summaryInMenu(context) ||
        size.width < 420 &&
            (size.height < 760 ||
                MediaQuery.textScalerOf(context).scale(14) > 18)) {
      return SafeArea(
          top: false,
          bottom: false,
          child:
              Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
            if (onPickRun != null)
              IconButton(
                  key: const Key('iso3d-pick-run'),
                  onPressed: onPickRun,
                  icon: const Icon(Icons.format_list_numbered),
                  tooltip: tr('Pokaż odcinek w 3D', 'Show run in 3D')),
            IconButton(
                key: const Key('iso3d-reset'),
                onPressed: onReset,
                icon: const Icon(Icons.center_focus_strong),
                tooltip: tr('Reset widoku', 'Reset view')),
            IconButton(
                key: const Key('iso3d-zoom-in'),
                onPressed: onZoomIn,
                icon: const Icon(Icons.zoom_in),
                tooltip: tr('Powiększ', 'Zoom in')),
            IconButton(
                key: const Key('iso3d-zoom-out'),
                onPressed: onZoomOut,
                icon: const Icon(Icons.zoom_out),
                tooltip: tr('Pomniejsz', 'Zoom out')),
            IconButton(
                key: const Key('iso3d-labels'),
                onPressed: onToggleLabels,
                isSelected: labelsOn,
                icon: const Icon(Icons.label_outline),
                selectedIcon: const Icon(Icons.label),
                tooltip: tr('Etykiety', 'Labels')),
            PopupMenuButton<OrbitCameraPreset>(
              key: const Key('iso3d-views'),
              tooltip: tr('Widoki i wymiary', 'Views and dimensions'),
              icon: const Icon(Icons.view_in_ar_outlined),
              onSelected: onView,
              itemBuilder: (c) => [
                if (_summaryInMenu(context))
                  PopupMenuItem(
                    enabled: false,
                    child: _Iso3dSummaryBar(
                        summary: summary, sceneTheme: sceneTheme, isoOnly: isoOnly),
                  ),
                for (final (key, value, label) in [
                  ('iso', OrbitCameraPreset.isometric, 'ISO 30°'),
                  (
                    'plan',
                    OrbitCameraPreset.plan,
                    tr('Góra (Plan)', 'Top (Plan)')
                  ),
                  ('front', OrbitCameraPreset.front, tr('Przód', 'Front')),
                  ('side', OrbitCameraPreset.side, tr('Bok', 'Side')),
                ])
                  CheckedPopupMenuItem(
                    key: Key('iso3d-view-$key'),
                    value: value,
                    checked: preset == value,
                    child: Text(label),
                  ),
                PopupMenuItem(
                  key: const Key('iso3d-theme'),
                  onTap: onToggleTheme,
                  child: Text(sceneTheme == Iso3dSceneTheme.dark
                      ? tr('Włącz jasne tło', 'Use light backdrop')
                      : tr('Włącz ciemne tło', 'Use dark backdrop')),
                ),
              ],
            ),
          ]));
    }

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
            if (onPickRun != null)
              FilledButton.tonalIcon(
                key: const Key('iso3d-pick-run'),
                onPressed: onPickRun,
                icon: const Icon(Icons.format_list_numbered),
                label: Text(tr('Odcinki', 'Runs')),
              ),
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
    this.english = false,
    Iso3dSceneTheme? sceneTheme,
    Brightness? brightness,
    this.showLabels = true,
    this.labelBounds,
    this.selectedRunId,
    this.selectedFittingId,
  }) : sceneTheme = sceneTheme ??
            (brightness == Brightness.dark
                ? Iso3dSceneTheme.dark
                : Iso3dSceneTheme.light);

  final PipeScene scene;
  final OrbitCamera camera;
  final bool english;
  final Iso3dSceneTheme sceneTheme;
  final bool showLabels;

  /// Canvas-local hit targets for labels that actually made it onto the
  /// screen. Shared across painter replacements that do not repaint.
  final Map<String, Rect>? labelBounds;
  final String? selectedRunId;
  final String? selectedFittingId;

  Brightness get brightness =>
      sceneTheme == Iso3dSceneTheme.dark ? Brightness.dark : Brightness.light;

  static const _sides = 16;

  @override
  void paint(Canvas canvas, Size size) {
    labelBounds?.clear();
    _paintBackground(canvas, size);
    if (scene.isEmpty) {
      _label(canvas, english ? 'No 3D geometry' : 'Brak geometrii 3D',
          Offset(size.width / 2, size.height / 2),
          center: true);
      return;
    }

    final arcs = elbowArcsForScene(scene);
    _paintGroundShadow(canvas, size);

    final solids = <_Facet>[];
    final keepClear = <Rect>[];
    final radiusScale = math.min(size.width, size.height) *
        .78 * 1.15 / (2 * math.max(camera.distanceMm, 1));
    for (final run in scene.runs) {
      final span = trimmedRun(run, arcs);
      final selected = run.id == selectedRunId;
      final a = camera.project(span.start, size)?.screen;
      final b = camera.project(span.end, size)?.screen;
      if (a != null && b != null) {
        final radius = run.odMm * radiusScale;
        // On long spools a real tube can be thinner than one logical
        // pixel. Outline it beneath the mesh, keeping the 3D scale intact.
        if (radius < 1.65) {
          canvas.drawLine(a, b, Paint()
            ..strokeCap = StrokeCap.round
            ..strokeWidth = 3.3
            ..color = brightness == Brightness.dark
                ? const Color(0xffa5c9e8) : const Color(0xff25465d));
        }
        // The compass stays visible even when the pipe labels are off.
        final steps = ((b - a).distance / 48).ceil().clamp(1, 16);
        for (var i = 0; i < steps; i++) {
          keepClear.add(Rect.fromPoints(Offset.lerp(a, b, i / steps)!,
                  Offset.lerp(a, b, (i + 1) / steps)!)
              .inflate(radius));
        }
      }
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
      if (arc.odMm * radiusScale < 1.65) {
        final center = camera.project(arc.pointAt(.5), size)?.screen;
        if (center != null) {
          canvas.drawCircle(center, 4, Paint()
            ..color = brightness == Brightness.dark
                ? const Color(0xff61dace) : const Color(0xff006857));
        }
      }
      solids.addAll(_elbow(arc, size));
      if (arc.showWelds) {
        solids.addAll(_weld(arc.tangentIn, arc.incoming, arc.odMm, size));
      }
      if(arc.runOutId.isEmpty) {
        solids.addAll(_openEnd(arc.tangentOut, arc.outgoing, arc.odMm, size));
      } else if (arc.showWelds) {
        solids.addAll(_weld(arc.tangentOut, arc.outgoing, arc.odMm, size));
      }
    }
    for (final fitting in scene.fittings) {
      Rect? bounds;
      for (final face in _fittingSolid(fitting, size,
          selected: fitting.id == selectedFittingId)) {
        solids.add(face);
        final box = face.path.getBounds();
        bounds = bounds?.expandToInclude(box) ?? box;
      }
      if (bounds != null) keepClear.add(bounds);
    }
    final axisBounds = _drawAxes(canvas, size, [
      ...keepClear,
      for (final fitting in scene.fittings)
        if (camera.project(fitting.at, size) case final point?)
          Rect.fromCircle(center: point.screen, radius: 16),
      for (final arc in arcs)
        for (final p in [arc.tangentIn, arc.pointAt(.5), arc.tangentOut])
          if (camera.project(p, size) case final point?)
            Rect.fromCircle(center: point.screen, radius: 5 + arc.odMm * radiusScale),
    ]);
    solids.sort((a, b) => b.depth.compareTo(a.depth));
    for (final facet in solids) {
      canvas.drawPath(facet.path, Paint()..color = facet.color);
    }
    for (final part in scene.fittings) {
      if (!part.missingBody && !scene.elbowIssues.containsKey(part.id)) continue;
      final anchor = camera.project(part.at, size)?.screen;
      if (anchor == null) continue;
      final tp = _painter('?', 13, color: const Color(0xFF723210));
      canvas.drawCircle(anchor, 10, Paint()..color = const Color(0xFFFFDB99));
      tp.paint(canvas, anchor - Offset(tp.width/2, tp.height/2));
      tp.dispose();
    }
    if (showLabels) _drawLabels(canvas, size, arcs, keepClear, axisBounds);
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

  Rect? _drawAxes(Canvas canvas, Size size, List<Rect> obstacles) {
    // Screen-space triad in the corner: same projected directions as the
    // route, without drawing through the pipe.
    final origin = camera.project(scene.centre, size);
    if (origin == null) return null;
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
    if (size.height < 72 || size.width < 72) return null;
    final axisLength = size.height < 100 ? 19.0 : 28.0;
    final rays = <({Offset end, Rect label, TextPainter text, Color color})>[];
    var footprint = Rect.fromCircle(center: Offset.zero, radius: 2);
    for (final (dir, label, base) in axes) {
      final color = sceneTheme == Iso3dSceneTheme.dark
          ? Color.lerp(base, Colors.white, .45)!
          : base;
      final tip = camera.project(scene.centre + dir * scene.spanMm * 0.2, size);
      if (tip == null) continue;
      final delta = tip.screen - origin.screen;
      if (delta.distance < 1) continue;
      final unit = delta / delta.distance;
      final end = unit * axisLength;
      final tp = _painter(_axisCaption(label, english), 12, color: color);
      var box = Rect.fromCenter(center: end + unit * 12,
          width: tp.width, height: tp.height);
      // Nearly edge-on axes can project to the same bearing.
      for (final other in rays) {
        if (!box.inflate(3).overlaps(other.label)) continue;
        final horizontal = unit.dx.abs() > unit.dy.abs();
        final shift = horizontal
            ? Offset(0, other.label.bottom + 3 - box.top)
            : Offset(other.label.right + 3 - box.left, 0);
        box = box.shift(shift);
      }
      rays.add((end: end, label: box, text: tp, color: color));
      footprint = footprint.expandToInclude(box).expandToInclude(
          Rect.fromPoints(Offset.zero, end).inflate(1));
    }
    if (rays.isEmpty) return null;

    // Move the entire triad as one. Reserve its measured footprint for CUT
    // tags even when the layout differs between ISO, plan and front views.
    final raw = footprint.inflate(5);
    final scale = math.min(1.0, math.min(size.width / raw.width, size.height / raw.height));
    final zone = Rect.fromPoints(raw.topLeft * scale, raw.bottomRight * scale);
    final right = math.max(0.0, size.width - zone.width);
    final bottom = math.max(0.0, size.height - zone.height);
    var position = Offset(0, bottom);
    var least = double.infinity;
    for (final candidate in [
      position,
      Offset(right, bottom),
      Offset(right, 0),
      if (size.height >= 140) const Offset(0, 39) else Offset.zero,
      Offset(0, bottom / 2),
      Offset(right, bottom / 2),
      Offset(right / 2, bottom),
    ]) {
      final area = candidate & zone.size;
      if (area.bottom > size.height || area.right > size.width) continue;
      if (size.height >= 140 && area.overlaps(const Rect.fromLTWH(0, 0, 158, 38))) {
        continue;
      }
      var cost = 0.0;
      for (final obstacle in obstacles) {
        if (!area.overlaps(obstacle)) continue;
        final hit = area.intersect(obstacle);
        cost += hit.width * hit.height;
        if (cost >= least) break;
      }
      if (cost < least) {
        position = candidate;
        least = cost;
        if (cost == 0) break;
      }
    }
    final anchor = (position - zone.topLeft) / scale;
    if (scale < 1) canvas..save()..scale(scale);
    for (final ray in rays) {
      canvas.drawLine(
          anchor,
          anchor + ray.end,
          Paint()
            ..color = ray.color
            ..strokeWidth = 1.8);
      ray.text.paint(canvas, anchor + ray.label.topLeft);
      ray.text.dispose();
    }
    if (scale < 1) canvas.restore();
    return position & zone.size;
  }

  bool _shared(PipeSceneVec point, PipeSceneRun self) {
    final node = identical(point, self.start) ? self.startNode : self.endNode;
    if (node != null && scene.fittings.any((f) => f.node == node &&
        (f.toolName == 'cap' || f.weldNeck != null ||
            f.kind == PipeSceneFittingKind.blindFlange))) {
      return true;
    }
    for(final run in scene.runs){
      if(identical(run,self)) continue;
      if(node!=null){
        if(run.startNode==node || run.endNode==node) return true;
      }else if((run.startNode==null && (run.start-point).length<.8) ||
          (run.endNode==null && (run.end-point).length<.8)){
        return true;
      }
    }
    return false;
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
      // Neighbouring sections must share the very same ring at each joint.
      // A chord-based basis opens visible slots on the outside of tight bends.
      final u = arc.planeNormal;
      final v0 = (pts[i] - arc.center).unit!;
      final v1 = (pts[i + 1] - arc.center).unit!;
      out.addAll(_ringPair(pts[i], pts[i + 1], (u: u, v: v0), radius, size,
          selected: selectedFittingId != null && selectedFittingId == arc.fittingId,
          endBasis: (u: u, v: v1)));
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
    ({PipeSceneVec u, PipeSceneVec v})? endBasis,
  }) {
    final out = <_Facet>[];
    for (var i = 0; i < _sides; i++) {
      final j = (i + 1) % _sides;
      final a0 = _ringPoint(a, basis, radius, i);
      final a1 = _ringPoint(a, basis, radius, j);
      final b1 = _ringPoint(b, endBasis ?? basis, radius, j);
      final b0 = _ringPoint(b, endBasis ?? basis, radius, i);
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
    if (dir == null || dir.dot(camera.basis.forward) <= 0) return const [];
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
        return _tee(fitting, size, selected: selected);
      case PipeSceneFittingKind.flange:
        if (fitting.checkFlange) return const [];
        if (fitting.weldNeck case final neck?) {
          return _weldNeck(fitting.at, neck, size, selected: selected);
        }
        return _flange(fitting.at, axis, od, size, selected: selected);
      case PipeSceneFittingKind.blindFlange:
        return _blindFlange(fitting.at, axis, od, size, selected: selected);
      case PipeSceneFittingKind.reducer:
        return _reducer(fitting, size, selected: selected);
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
      case PipeSceneFittingKind.other:
        // Unknown ends and weld marks must not become a stub of pipe.
        if (fitting.toolName != 'cap') return const [];
        return _disc(fitting.at, -axis, od / 2, size, selected: selected);
      case PipeSceneFittingKind.olet:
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
    Size size, {
    bool selected = false,
  }) {
    final body = fitting.tee;
    if (body == null) return const [];
    final left = fitting.at - body.axis * body.c;
    final right = fitting.at + body.axis * body.c;
    final outlet = fitting.at + body.branch * body.m;
    final welded = fitting.connection == SceneConnection.welded ||
        fitting.connection == SceneConnection.sketch;
    return [
      ..._tube(left, right, body.runOd, size, slices: 10, selected: selected),
      ..._tube(fitting.at, outlet, body.branchOd, size,
          slices: 6, selected: selected),
      if (welded) ...[
        ..._weld(left, body.axis, body.runOd, size),
        ..._weld(right, body.axis, body.runOd, size),
        ..._weld(outlet, body.branch, body.branchOd, size),
      ],
    ];
  }

  List<_Facet> _weldNeck(
    PipeSceneVec face,
    WeldNeckBody body,
    Size size, {
    bool selected = false,
  }) {
    final axis = body.outward;
    final basis = _basis(axis);
    final front = axis.dot(camera.basis.forward) > 0;
    final weld = body.weld(face);
    final row = body.outline;
    final plate = row?.plate ?? body.length * .32;
    final outer = (row?.outer ?? body.od * 1.95) / 2;
    final hub = (row?.hub ?? body.od * 1.2) / 2;
    final back = face - axis * plate;
    final out = <_Facet>[];
    // Only the visible side of the plate carries a bore and drilling marks.
    // The entire face is one layer. Sorting its sectors independently of
    // the bolt holes would cover half of the holes on oblique views.
    final normal = front ? axis : -axis;
    final plane = front ? face : back;
    final inner = front ? body.bore / 2 : hub;
    final bevel = weld + axis * ((body.length - plate) * .18);
    out.addAll(_tube(weld, bevel, body.od, size, slices: 1, selected: selected));
    const count = 48;
    PipeSceneVec spoke(int i) {
      final angle = 2 * math.pi * i / count;
      return basis.u * math.cos(angle) + basis.v * math.sin(angle);
    }
    for (var i = 0; i < count; i++) {
      final u = spoke(i), v = spoke(i + 1);
      final radial = (u + v).unit!;
      void quad(PipeSceneVec a, PipeSceneVec b, double r0, double r1,
          PipeSceneVec n) {
        if (n.dot(camera.basis.forward) <= 0) return;
        final facet = _projectQuad(
            a + u * r0, a + v * r0, b + v * r1, b + u * r1, size);
        if (facet != null) {
          out.add(_Facet(facet.path, facet.depth, _paintSteel(n, selected)));
        }
      }
      final slope = (hub - body.od / 2) / (back - bevel).length;
      quad(bevel, back, body.od / 2, hub, radial - axis * slope);
      quad(back, face, outer, outer, radial);
    }
    Path circle(PipeSceneVec at, double r) {
      final pts = <Offset>[];
      for (var i = 0; i < count; i++) {
        final p = camera.project(at + spoke(i) * r, size);
        if (p == null) return Path();
        pts.add(p.screen);
      }
      return Path()..addPolygon(pts, true);
    }
    final centerDepth = camera.project(plane, size)?.depth;
    if (centerDepth == null) return out;
    final normalDot = normal.dot(camera.basis.forward);
    final depth = centerDepth - (front
        ? outer * math.sqrt(math.max(0, 1 - normalDot * normalDot))
        : 0);
    final platePath = circle(plane, outer)
      ..fillType = PathFillType.evenOdd
      ..addPath(circle(plane, inner), Offset.zero);
    out.add(_Facet(platePath, depth, _paintSteel(normal, selected)));
    void opening(PipeSceneVec at, double r) {
      out.add(_Facet(circle(at, r), depth - .4, const Color(0xFF1C2428)));
    }
    if (front) opening(face, inner);
    if (row != null) {
      for (var i = 0; i < body.holes; i++) {
        final angle = 2 * math.pi * (i + .5) / body.holes;
        final center = plane +
            (basis.u * math.cos(angle) + basis.v * math.sin(angle)) *
                (row.pitch / 2);
        opening(center, row.hole / 2);
      }
    }
    out.addAll(_weld(weld, axis, body.od, size));
    return out;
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
    Size size, {
    bool selected = false,
  }) {
    final body = fitting.reducer;
    if (body == null) return const [];
    final axis = body.axis;
    final start = fitting.at - axis * body.half;
    final end = fitting.at + axis * body.half;
    final basis = _basis(axis);
    final out = <_Facet>[];
    final r0 = body.largeOd / 2, r1 = body.smallOd / 2;
    // Keep the bevel transitions tangent to the adjoining cylindrical ends.
    // The full face-to-face length and both ODs come from the reviewed data.
    const rings = 10;
    PipeSceneVec point(double t, int i) {
      final blend=t*t*(3-2*t);
      return _ringPoint(start+axis*(body.length*t),basis,r0+(r1-r0)*blend,i);
    }
    for (var k=0;k<rings;k++) {
      final a=k/rings,b=(k+1)/rings,mid=(k+.5)/rings;
      final slope=(r0-r1)*6*mid*(1-mid)/body.length;
      for (var i = 0; i < _sides; i++) {
        final j = (i + 1) % _sides;
        final facet = _projectQuad(point(a,i),point(a,j),point(b,j),point(b,i),size);
        if (facet == null) continue;
        final radial = (_ringPoint(start,basis,1,i)-start);
        final n=(radial+axis*slope).unit??basis.u;
        out.add(_Facet(facet.path, facet.depth, _paintSteel(n, selected)));
      }
    }
    if (fitting.connection==SceneConnection.welded || fitting.connection==SceneConnection.sketch) {
      out.addAll(_weld(start,axis,body.largeOd,size));
      out.addAll(_weld(end,axis,body.smallOd,size));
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
    final steel = _steel(normal);
    if (!selected) return steel;
    return Color.lerp(steel, const Color(0xFF2F80ED), 0.42)!;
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

  void _drawLabels(
      Canvas canvas, Size size, List<ElbowArc> arcs, List<Rect> keepClear,
      Rect? axisBounds) {
    bool crosses(Offset a, Offset b, Offset c, Offset d) {
      double side(Offset p, Offset q, Offset r) =>
          (q.dx - p.dx) * (r.dy - p.dy) - (q.dy - p.dy) * (r.dx - p.dx);
      if (!Rect.fromPoints(a, b).inflate(.01).overlaps(Rect.fromPoints(c, d))) {
        return false;
      }
      return side(a, b, c) * side(a, b, d) <= 0 &&
          side(c, d, a) * side(c, d, b) <= 0;
    }

    // The bounding box of a diagonal leader can cover several free slots
    // around a tee. Only reject a label when the line really touches it.
    bool throughTag(Offset a, Offset b, Rect tag) {
      final r = tag.inflate(1);
      if (!r.overlaps(Rect.fromPoints(a, b))) return false;
      return r.contains(a) || r.contains(b) ||
          crosses(a, b, r.topLeft, r.topRight) ||
          crosses(a, b, r.topRight, r.bottomRight) ||
          crosses(a, b, r.bottomRight, r.bottomLeft) ||
          crosses(a, b, r.bottomLeft, r.topLeft);
    }

    final accent = sceneTheme == Iso3dSceneTheme.dark
        ? const Color(0xFFFFCB82) : const Color(0xFF92400B);
    final emphasis = sceneTheme == Iso3dSceneTheme.dark
        ? const Color(0xFFA9D7FF) : const Color(0xFF145093);
    final pipes = <String, (Offset, Offset)>{};
    final verticalFirst = scene.runs.length >= 4 &&
        scene.fittings.any((f) => f.kind == PipeSceneFittingKind.reducer);
    final labels = <({PipeSceneRun run, TextPainter tp, Offset anchor,
        Offset side, Offset along})>[];
    final obstacles = <Rect>[
      ...keepClear,
      const Rect.fromLTWH(0, 0, 158, 38),
      if (axisBounds != null) axisBounds,
      for (final fitting in scene.fittings)
        if (camera.project(fitting.at, size) case final point?)
          Rect.fromCircle(center: point.screen, radius: 34),
    ];
    // Reserve the first free label slot for the selected run.
    final ordered = selectedRunId == null ? scene.runs : [
      ...scene.runs.where((r) => r.id == selectedRunId),
      ...scene.runs.where((r) => r.id != selectedRunId),
    ];
    for (final run in ordered) {
      final span = trimmedRun(run, arcs);
      final a = camera.project(span.start, size);
      final b = camera.project(span.end, size);
      if (a == null || b == null) continue;
      if (ordered.length <= 24 || run.id == selectedRunId) {
        pipes[run.id] = (a.screen, b.screen);
      }
      final center = (a.screen + b.screen) * .5;
      final dir = b.screen - a.screen;
      final cut = run.cutMm;
      final dn = run.dn == null ? '' : '  DN${run.dn}';
      final title = '${run.label}  ${_axisCaption(run.routeDirectionLabel, english)}$dn';
      final split = size.width < 540 && (cut != null || scene.runs.length > 2);
      final text = '$title${split ? "\n" : "  "}ISO ${_isoText(run.lengthMm)}'
          '${cut == null ? "" : "  CUT ${_isoText(cut)}"}';
      final tp = run.printConflict
          ? _painter('$text ?', 11, color: accent)
          : _painter(text, 11);
      var side = const Offset(0, -1);
      var along = const Offset(1, 0);
      if (dir.distance > .01) {
        along = dir / dir.distance;
        side = Offset(-along.dy, along.dx);
        if (side.dy > 0) side = -side;
      }
      // A clamp after collision resolution used to put two labels on
      // top of each other at the edge of a phone. Check the final bounds,
      // including space for the valve, compass and previously placed tags.
      final w = tp.width + 10, h = tp.height + 6;
      if (w > size.width - 8 ||
          h > size.height - 8 ||
          !(Offset.zero & size).contains(center)) {
        tp.dispose();
        continue;
      }
      labels.add((run: run, tp: tp, anchor: center, side: side, along: along));
    }

    Offset leaderTip(int i, Rect rect) {
      final item = labels[i], anchor = item.anchor;
      final near = Offset(anchor.dx.clamp(rect.left, rect.right),
          anchor.dy.clamp(rect.top, rect.bottom));
      final d = near - anchor;
      // A vertical leg pointing straight up into a wide caption looks
      // like an extension of the pipe. Try the middle of the visible edge.
      if ((d.dx * item.side.dx + d.dy * item.side.dy).abs() < .25 * d.distance) {
        return d.dy.abs() > d.dx.abs()
            ? Offset(rect.center.dx, near.dy)
            : Offset(near.dx, rect.center.dy);
      }
      return near;
    }

    // Work on projected labels only. The order and identity of the runs
    // in the source drawing, the CUT list and the picker stay unchanged.
    ({Map<int, Rect> boxes, int cost}) place(Iterable<int> order,
        {Map<int, Rect> preferred = const {}}) {
      var cost = 0;
      final leaders = <(Offset, Offset)>[];
      final tags = <Rect>[];
      final placed = [...obstacles];
      final boxes = <int, Rect>{};
      for (final index in order) {
        final item = labels[index];
        final run = item.run, anchor = item.anchor;
        final along = item.along, side = item.side;
        final w = item.tp.width + 10, h = item.tp.height + 6;
        Rect? rect;
        var best = 1 << 30;
        for (final delta in [
          if (preferred[index] case final slot?) slot.center - anchor,
          // A short vertical leader avoids occupying the neighbouring pipe's
          // label slot on a compact offset with a reducer.
          if (verticalFirst)
            for (final distance in const [55.0, 85.0, 115.0]) ...[
              Offset(0, -distance),
              Offset(0, distance),
            ],
          // A level pointer keeps the drop leg clear of adjacent elbows.
          if (along.dx.abs() < .1) ...[
            Offset(w / 2 + 40, 0),
            Offset(-w / 2 - 40, 0),
          ],
          for (final slide in const [0.0, 28.0, -28.0, 56.0, -56.0]) ...[
            side * 47 + along * slide,
            -side * 47 + along * slide,
          ],
          for (final distance in const [55.0, 85.0, 115.0, 145.0, 180.0, 220.0]) ...[
            for (final dx in [w/2 + 60, -w/2 - 60]) ...[
              Offset(dx, -distance),
              Offset(dx, distance),
            ],
            side * (distance + w/2),
            -side * (distance + w/2),
            for (final dx in [w/2 + 25, -w/2 - 25]) ...[
              Offset(dx, -distance),
              Offset(dx, distance),
            ],
            if (!verticalFirst || distance > 115) ...[
              Offset(0, -distance),
              Offset(0, distance),
            ],
            Offset(distance, 0),
            Offset(-distance, 0),
          ],
          if (labels.length <= 20)
            for (final gap in const [10.0, 36.0, 85.0])
              for (final dy in const [0.0, -28.0, 28.0, -68.0, 68.0, -98.0, 98.0]) ...[
                Offset(w / 2 + gap, dy),
                Offset(-w / 2 - gap, dy),
              ],
        ]) {
          final p = anchor + delta;
          final candidate = Rect.fromLTWH(
              (p.dx - w / 2).clamp(4.0, size.width - w - 4),
              (p.dy - h / 2).clamp(4.0, size.height - h - 4),
              w,
              h);
          final margin = candidate.inflate(4);
          if (placed.any((other) => other.overlaps(margin))) {
            continue;
          }
          final tip = leaderTip(index, candidate);
          final pointer = tip - anchor;
          if ((pointer.dx * side.dx + pointer.dy * side.dy).abs() <
              .25 * pointer.distance) {
            continue;
          }
          if ((axisBounds != null && throughTag(anchor, tip, axisBounds)) ||
              tags.any((tag) => throughTag(anchor, tip, tag)) ||
              leaders.any((link) => throughTag(link.$1, link.$2, candidate))) {
            continue;
          }
          // A leader crossing another branch can appear to point to
          // the wrong pipe. Prefer the first clear route, with a bounded
          // fallback when a cluster cannot be separated on this screen.
          var penalty = 0;
          for (final link in leaders) {
            if (crosses(anchor, tip, link.$1, link.$2)) penalty += 3;
          }
          if (penalty >= best) continue;
          for (final pipe in pipes.entries) {
            if (pipe.key == run.id) continue;
            if (crosses(anchor, tip, pipe.value.$1, pipe.value.$2)) {
              penalty += pipe.key == selectedRunId ? 5 : 1;
              if (penalty >= best) break;
            }
          }
          if (penalty >= best) continue;
          rect = candidate;
          best = penalty;
          if (best == 0) break;
        }
        if (rect == null) continue;
        cost += best;
        boxes[index] = rect;
        placed.add(rect);
        tags.add(rect);
        leaders.add((anchor, leaderTip(index, rect)));
      }
      return (boxes: boxes, cost: cost);
    }

    final ids = List.generate(labels.length, (i) => i);
    var layout = place(ids);
    if ((layout.boxes.length < ids.length || layout.cost > 0) && ids.length <= 20) {
      // Reserve room for wider captions first when a dense cluster
      // blocked a neighbouring pipe. Keep the selected pipe first.
      final alternate = [...ids]..sort((a, b) {
        if (a == b) return 0;
        final width = labels[b].tp.width.compareTo(labels[a].tp.width);
        return width != 0 ? width : a.compareTo(b);
      });
      for (final order in [alternate, ids.reversed]) {
        final retry = place(order.where((i) => labels[i].run.id == selectedRunId)
            .followedBy(order.where((i) => labels[i].run.id != selectedRunId)));
        if (retry.boxes.length > layout.boxes.length ||
            retry.boxes.length == layout.boxes.length && retry.cost < layout.cost) {
          layout = retry;
        }
        if (layout.cost == 0 && layout.boxes.length == ids.length) break;
      }
    }
    // On compact routes two adjacent labels may fit only on the same
    // side. Retry their slots in the opposite order, measuring each actual
    // caption again so that neither text nor tap targets are exchanged.
    if (layout.cost > 0 && ids.length <= 8 && layout.boxes.length == ids.length) {
      final slots = layout.boxes;
      Offset tip(int i) => leaderTip(i, slots[i]!);
      var attempts = 0;
      swaps:
      for (final i in ids) {
        for (final j in ids.skip(i + 1)) {
          if (!crosses(labels[i].anchor, tip(i), labels[j].anchor, tip(j))) continue;
          final retry = place(ids, preferred: {...slots, i: slots[j]!, j: slots[i]!});
          if (retry.boxes.length == ids.length && retry.cost < layout.cost) layout = retry;
          if (layout.cost == 0 || ++attempts == 3) break swaps;
        }
      }
    }
    final boxes = layout.boxes;
    for (final index in ids) {
      final item = labels[index];
      final run = item.run, tp = item.tp;
      final rect = boxes[index];
      if (rect == null) {
        tp.dispose();
        continue;
      }
      final anchor = item.anchor;
      final tip = leaderTip(index, rect);
      labelBounds?[run.id] = rect;
      final selected = run.id == selectedRunId;
      canvas.drawLine(
        anchor,
        tip,
        Paint()
          ..color = selected ? emphasis : (sceneTheme == Iso3dSceneTheme.dark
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
          ..color = run.printConflict
              ? accent
              : selected ? emphasis : (sceneTheme == Iso3dSceneTheme.dark
                  ? const Color(0xFF7F97A3)
                  : const Color(0xFF8A8478))
          ..style = PaintingStyle.stroke
          ..strokeWidth = selected ? 2 : 1,
      );
      tp.paint(canvas, Offset(rect.left + 5, rect.top + 3));
      tp.dispose();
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
    if (size.height < 140) return;
    final labels = scene.frame == PipeSceneFrame.geographic
        ? _axisCaption('N  S  E  W  UP  DOWN', english)
        : english
            ? 'I  II  III   ·   isometric 30°'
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
    tp.dispose();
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
      oldDelegate.english != english ||
      oldDelegate.sceneTheme != sceneTheme ||
      oldDelegate.showLabels != showLabels ||
      oldDelegate.labelBounds != labelBounds ||
      oldDelegate.selectedRunId != selectedRunId ||
      oldDelegate.selectedFittingId != selectedFittingId;
}

class _Facet {
  _Facet(this.path, this.depth, this.color);
  final Path path;
  final double depth;
  final Color color;
}
