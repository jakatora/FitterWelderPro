import '../../widgets/workshop_app_bar.dart';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import '../../i18n/app_language.dart';
import 'pid_reader.dart';
import 'pid_photo_contrast.dart';
import 'pid_viewport.dart' show drawingRect;

class PidPartLocation extends StatefulWidget {
  const PidPartLocation(
      {super.key,
      required this.drawing,
      required this.region,
      required this.title,
      this.zoomOnOpen = false,
      this.footer,
      this.turns = 0,
      this.minVisibleSpan = 0,
      this.area = false});
  final int turns;
  final Widget? footer;
  // Keep the surroundings of a small point visible in drawing coordinates.
  final double minVisibleSpan;
  final bool area, zoomOnOpen;
  final PidDrawing drawing;
  final Rect region;
  final String title;
  @override
  State<PidPartLocation> createState() => _PidPartLocationState();
}

class _PidPartLocationState extends State<PidPartLocation> {
  bool contrast = false;
  Size? lastFit;
  final transform = TransformationController();
  @override
  void dispose() {
    transform.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    String tr(String pl, String en) => context.tr(pl: pl, en: en);
    final screen = MediaQuery.sizeOf(context);
    final side = widget.footer != null && screen.width >= 580 && screen.width > screen.height;
    return Dialog.fullscreen(
        child: Scaffold(
            bottomNavigationBar: side || widget.footer == null ? null : ConstrainedBox(
                constraints: BoxConstraints(maxHeight: screen.height * .43),
                child: widget.footer),
            appBar: workshopAppBar(context,
                leading: const CloseButton(),
                title: Text(widget.title, maxLines: 1, overflow: TextOverflow.ellipsis),
                actions: [
                  PidContrastButton(
                      enabled: contrast, toggle: () => setState(() => contrast = !contrast))
                ]),
            body: SafeArea(child: Row(children: [
              Expanded(child: LayoutBuilder(builder: (ctx, bounds) {
              final stack = bounds.maxWidth < 298 + 120 * (MediaQuery.textScalerOf(context).scale(14) / 14 - 1);
              final controls = math.min(bounds.maxHeight * .48, stack ? 116.0 : 68.0);
              final viewport = Size(bounds.maxWidth, math.max(1.0, bounds.maxHeight - controls));
              final fit = applyBoxFit(BoxFit.contain, const Size(4, 3),
                  widget.turns.isOdd ? viewport.flipped : viewport).destination;
              final sheet = drawingRect(fit, widget.drawing);
              final toScreen = sheet.width / widget.drawing.width;
              final rect = Rect.fromLTRB(
                  widget.region.left * toScreen + sheet.left,
                  widget.region.top * toScreen + sheet.top,
                  widget.region.right * toScreen + sheet.left,
                  widget.region.bottom * toScreen + sheet.top);
              void zoomToRegion() {
                final span = math.max(1.0, widget.minVisibleSpan * toScreen);
                final scale = math
                    .min(fit.width / math.max(span, rect.width / .52),
                        fit.height / math.max(span, rect.height / .52))
                    .clamp(1.0, 12.0);
                final x =
                    (fit.width / 2 - rect.center.dx * scale).clamp(fit.width * (1 - scale), 0.0);
                final y =
                    (fit.height / 2 - rect.center.dy * scale).clamp(fit.height * (1 - scale), 0.0);
                transform.value = Matrix4.identity()
                  ..translateByDouble(x, y, 0, 1)
                  ..scaleByDouble(scale, scale, scale, 1);
              }

              // Feedback under the image can change its fitted size. A matrix
              // in old pixels would move the selected point out of the viewer.
              // Respect the user's explicit switch back to the full sheet.
              if (widget.zoomOnOpen && fit != lastFit && fit.width > 0 && fit.height > 0) {
                final refocus = lastFit == null || transform.value.getMaxScaleOnAxis() > 1.001;
                lastFit = fit;
                if (refocus) {
                  WidgetsBinding.instance.addPostFrameCallback((_) {
                    if (mounted && lastFit == fit) zoomToRegion();
                  });
                }
              }
              return Column(children: [
                Expanded(
                    child: Center(
                        child: RotatedBox(quarterTurns: widget.turns,
                          child: SizedBox.fromSize(
                            size: fit,
                            child: ColoredBox(
                                color: const Color(0xff111b26),
                                child: InteractiveViewer(
                                    key: const ValueKey('location-view'),
                                    transformationController: transform,
                                    maxScale: 12,
                                    child: Stack(fit: StackFit.expand, children: [
                                      pidPhotoContrast(
                                          Image.memory(widget.drawing.displayImage,
                                              fit: BoxFit.contain,
                                              filterQuality: FilterQuality.high),
                                          contrast),
                                      IgnorePointer(
                                          child: ValueListenableBuilder<Matrix4>(
                                              valueListenable: transform,
                                              builder: (context, matrix, child) => CustomPaint(
                                                  painter:
                                                      _Locator(rect, matrix.getMaxScaleOnAxis()))))
                                    ]))))))),
                SizedBox(
                    height: controls,
                    child: Center(child: SingleChildScrollView(child: Wrap(
                      alignment: WrapAlignment.center,
                      spacing: 6,
                      children: [
                      TextButton.icon(
                          onPressed: () => transform.value = Matrix4.identity(),
                          icon: const Icon(Icons.fit_screen),
                          label: Text(tr('Cały arkusz', 'Full sheet'))),
                      FilledButton.tonalIcon(
                          onPressed: zoomToRegion,
                          icon: const Icon(Icons.zoom_in),
                          label: Text(widget.area
                              ? tr('Zbliż fragment', 'Zoom to area')
                              : tr('Zbliż symbol', 'Zoom to symbol')))
                    ]))))
              ]);
            })),
              if (side)
                SizedBox(width: math.min(380.0, screen.width * .45), child: widget.footer),
            ]))));
  }
}

class _Locator extends CustomPainter {
  const _Locator(this.area, this.zoom);
  final Rect area;
  final double zoom;
  @override
  void paint(Canvas canvas, Size size) {
    final rect = Rect.fromCenter(
        center: area.center,
        width: math.max(area.width + 6 / zoom, 20 / zoom),
        height: math.max(area.height + 6 / zoom, 20 / zoom));
    final arms = math.min(12 / zoom, rect.shortestSide * .35);
    final path = Path();
    for (final (p, x, y) in [
      (rect.topLeft, 1, 1),
      (rect.topRight, -1, 1),
      (rect.bottomRight, -1, -1),
      (rect.bottomLeft, 1, -1)
    ]) {
      path.moveTo(p.dx + x * arms, p.dy);
      path.lineTo(p.dx, p.dy);
      path.lineTo(p.dx, p.dy + y * arms);
    }
    final pen = Paint()
      ..style = PaintingStyle.stroke
      ..strokeJoin = StrokeJoin.round
      ..strokeCap = StrokeCap.round;
    canvas.drawPath(
        path,
        pen
          ..strokeWidth = 5 / zoom
          ..color = const Color(0xff342723));
    canvas.drawPath(
        path,
        pen
          ..strokeWidth = 2.5 / zoom
          ..color = const Color(0xffffb14f));
  }

  @override
  bool shouldRepaint(_Locator old) => old.area != area || old.zoom != zoom;
}
