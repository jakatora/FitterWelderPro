import 'dart:io';
import 'package:flutter/material.dart';
import '../i18n/app_language.dart';
import 'workshop_app_bar.dart';

/// Use one bounded decode for the scanner, cut review and measurement view.
/// A width-only target can otherwise expand a narrow strip to many megapixels.
ResizeImage scanDrawingImage(File file) => ResizeImage(FileImage(file),
    width: 2048, height: 2048, policy: ResizeImagePolicy.fit);

/// Compare with the original local sheet. Only a unique local OCR reading
/// supplies a focus rectangle. All other previews start at the full sheet.
class ScanPhotoComparison extends StatefulWidget {
  const ScanPhotoComparison(
      {super.key,
      this.path,
      this.preview,
      required this.title,
      required this.fields,
      required this.actions})
      : photoOnly = false,
        dimension = null,
        assert((path == null) != (preview == null));

  /// Scanner preview before any request, without a path or editing actions.
  const ScanPhotoComparison.photo(
      {super.key,
      required ImageProvider image,
      required this.title,
      this.dimension})
      : preview = image,
        photoOnly = true,
        path = null,
        fields = const SizedBox.shrink(),
        actions = const [];

  final bool photoOnly;
  final Rect? dimension;
  final String? path;
  final ImageProvider? preview;
  final String title;
  final Widget fields;
  final List<Widget> actions;
  @override
  State<ScanPhotoComparison> createState() => _ScanPhotoComparisonState();
}

class _ScanPhotoComparisonState extends State<ScanPhotoComparison> {
  final transform = TransformationController();
  final scroll = ScrollController();
  bool full = false;
  int turns = 0;
  Offset? detail;
  Size? viewport;
  Size? raster;
  late final ImageProvider source =
      widget.preview ?? scanDrawingImage(File(widget.path!));
  late final ImageStream stream = source.resolve(ImageConfiguration.empty);
  late final ImageStreamListener measure = ImageStreamListener((info, _) {
    raster = Size(info.image.width.toDouble(), info.image.height.toDouble());
    info.dispose();
    if (mounted && widget.dimension != null) setState(() {});
  }, onError: (Object error, StackTrace? trace) {});

  @override
  void initState() {
    super.initState();
    stream.addListener(measure);
  }

  // Keep the same point on the contained photo at the centre, even when
  // changing orientation, opening the keyboard or leaving full screen.
  void trackViewport(Size size) {
    final previous = viewport;
    viewport = size;
    if (previous == null ||
        previous == size ||
        previous.isEmpty ||
        size.isEmpty) {
      return;
    }
    final scale = transform.value.getMaxScaleOnAxis();
    if (scale <= 1) return;
    final image = (turns.isOdd ? raster?.flipped : raster) ?? previous;
    final before = applyBoxFit(BoxFit.contain, image, previous).destination;
    final after = applyBoxFit(BoxFit.contain, image, size).destination;
    final delta = transform.toScene(previous.center(Offset.zero)) -
        previous.center(Offset.zero);
    final target =
        size.center(Offset.zero) + delta * (after.width / before.width);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && viewport == size) centre(size, target, scale);
    });
  }

  @override
  void dispose() {
    stream.removeListener(measure);
    scroll.dispose();
    transform.dispose();
    super.dispose();
  }

  String tr(String pl, String en) => context.tr(pl: pl, en: en);

  void expand() {
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() => full = !full);
  }

  void zoom(Size size, double factor) {
    final matrix = transform.value;
    final old = matrix.getMaxScaleOnAxis();
    final scale = (old * factor).clamp(1.0, 12.0);
    final anchor = transform.toScene(size.center(Offset.zero));
    centre(size, anchor, scale);
  }

  void centre(Size size, Offset anchor, double scale) {
    double offset(double focus, double extent) =>
        (extent / 2 - focus * scale).clamp(extent * (1 - scale), 0.0);
    transform.value = Matrix4.identity()
      ..setEntry(0, 0, scale)
      ..setEntry(1, 1, scale)
      ..setEntry(2, 2, scale)
      ..setEntry(0, 3, offset(anchor.dx, size.width))
      ..setEntry(1, 3, offset(anchor.dy, size.height));
  }

  bool _framed = false;

  Widget _markedPhoto(Widget image, Size size) {
    final focus = widget.dimension, original = raster;
    if (focus == null || original == null || size.isEmpty) return image;
    // The marker rotates and scales with the photo, including its letterbox.
    final frame = turns.isOdd ? size.flipped : size;
    final bitmap = Alignment.center.inscribe(
        applyBoxFit(BoxFit.contain, original, frame).destination,
        Offset.zero & frame);
    final box = Rect.fromLTWH(
        bitmap.left + focus.left * bitmap.width,
        bitmap.top + focus.top * bitmap.height,
        focus.width * bitmap.width,
        focus.height * bitmap.height);
    if (!_framed && !box.isEmpty) {
      final turn = turns;
      _framed = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted ||
            viewport != size ||
            turns != turn ||
            transform.value.getMaxScaleOnAxis() != 1) {
          return;
        }
        final scale = (size.width * .42 / box.longestSide).clamp(1.0, 7.0);
        final p = box.center;
        final anchor = switch (turn) {
          1 => Offset(frame.height - p.dy, p.dx),
          2 => Offset(frame.width - p.dx, frame.height - p.dy),
          3 => Offset(p.dy, frame.width - p.dx),
          _ => p,
        };
        centre(size, anchor, scale);
      });
    }
    return Stack(fit: StackFit.expand, children: [
      image,
      Positioned.fromRect(
          rect: box.inflate(3),
          child: IgnorePointer(
              child: Container(
            key: const Key('iso-box'),
            decoration: BoxDecoration(
              border: Border.all(color: Colors.white, width: .75),
              borderRadius: BorderRadius.circular(3),
            ),
            child: DecoratedBox(
              decoration: BoxDecoration(
                border: Border.all(color: const Color(0xff06685e), width: 1.2),
                borderRadius: BorderRadius.circular(2),
              ),
            ),
          )))
    ]);
  }

  Widget sheet(Size size) {
    final image = Image(
        image: source,
        fit: BoxFit.contain,
        semanticLabel: tr('Zdjęcie izometrii', 'Original isometric'),
        errorBuilder: (_, error, stack) => Center(
            child: SingleChildScrollView(
                padding: const EdgeInsets.all(12),
                child: Text(
                    tr('Nie udało się otworzyć zdjęcia. Porównaj wymiar z oryginałem.',
                        'Could not open the photo. Check the original drawing.'),
                    textAlign: TextAlign.center))));
    final viewer = InteractiveViewer(
      key: const Key('iso-source-viewport'),
      transformationController: transform,
      minScale: widget.photoOnly ? 1 : .8,
      maxScale: 12,
      child: SizedBox.expand(
        child: widget.photoOnly
            ? RotatedBox(
                key: const Key('iso-preview-rotation'),
                quarterTurns: turns,
                child: _markedPhoto(image, size))
            : image,
      ),
    );
    if (!widget.photoOnly) return viewer;
    return GestureDetector(
      onDoubleTapDown: (tap) => detail = tap.localPosition,
      onDoubleTap: () {
        final scale = transform.value.getMaxScaleOnAxis();
        if (scale > 1) {
          transform.value = Matrix4.identity();
        } else {
          centre(
              size, transform.toScene(detail ?? size.center(Offset.zero)), 4);
        }
      },
      child: viewer,
    );
  }

  Widget drawing() {
    final colors = Theme.of(context).colorScheme;
    return Material(
        color: colors.surfaceContainerLow,
        child: LayoutBuilder(builder: (context, box) {
          final size = Size(box.maxWidth, box.maxHeight - 48);
          trackViewport(size);
          return Column(children: [
            Expanded(child: ClipRect(child: sheet(size))),
            SizedBox(
                height: 48,
                child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                    children: [
                      IconButton(
                          key: const Key('iso-minus'),
                          tooltip: tr('Oddal', 'Zoom out'),
                          onPressed: () => zoom(size, .5),
                          icon: const Icon(Icons.zoom_out)),
                      IconButton(
                          key: const Key('iso-plus'),
                          tooltip: tr('Przybliż', 'Zoom in'),
                          onPressed: () => zoom(size, 2),
                          icon: const Icon(Icons.zoom_in)),
                      IconButton(
                          key: const Key('iso-fit'),
                          tooltip: tr('Cały rysunek', 'Fit drawing'),
                          onPressed: () => transform.value = Matrix4.identity(),
                          icon: const Icon(Icons.fit_screen_outlined)),
                      if (widget.dimension != null && size.width >= 240)
                        IconButton(
                            key: const Key('iso-locate'),
                            tooltip: tr('Pokaż wymiar', 'Locate dimension'),
                            onPressed: () {
                              transform.value = Matrix4.identity();
                              setState(() => _framed = false);
                            },
                            icon: const Icon(Icons.my_location)),
                      if (widget.photoOnly)
                        IconButton(
                          key: const Key('iso-preview-turn'),
                          tooltip: tr('Obróć widok w lewo', 'Rotate view left'),
                          onPressed: () {
                            final focusAgain = widget.dimension != null &&
                                transform.value.getMaxScaleOnAxis() > 1;
                            transform.value = Matrix4.identity();
                            setState(() {
                              _framed = !focusAgain;
                              turns = (turns + 3) % 4;
                            });
                          },
                          icon:
                              const Icon(Icons.rotate_90_degrees_ccw_outlined),
                        )
                      else
                        IconButton(
                            key: const Key('iso-full'),
                            tooltip: full
                                ? (widget.preview == null
                                    ? tr('Wróć do wymiaru', 'Back to dimension')
                                    : tr('Wróć do porównania',
                                        'Back to comparison'))
                                : tr('Pełny ekran', 'Full screen'),
                            onPressed: expand,
                            icon: Icon(full
                                ? Icons.fullscreen_exit
                                : Icons.fullscreen)),
                    ]))
          ]);
        }));
  }

  @override
  Widget build(BuildContext context) {
    if (widget.photoOnly) {
      return Scaffold(
        appBar: workshopAppBar(context, title: Text(widget.title)),
        body: SafeArea(child: drawing()),
      );
    }
    final media = MediaQuery.of(context);
    final keyboard = media.viewInsets.bottom > 0;
    return PopScope<Object?>(
        canPop: !full,
        onPopInvokedWithResult: (popped, _) {
          if (!popped && full) expand();
        },
        child: Scaffold(
            appBar: workshopAppBar(context,
                title: Text(widget.title),
                leading: full ? BackButton(onPressed: expand) : null,
                actions: [
                  if (keyboard)
                    IconButton(
                        icon: const Icon(Icons.keyboard_hide_outlined),
                        tooltip: tr('Schowaj klawiaturę', 'Hide keyboard'),
                        onPressed: () =>
                            FocusManager.instance.primaryFocus?.unfocus())
                ]),
            body: SafeArea(child: LayoutBuilder(builder: (context, box) {
              final wide = box.maxWidth >= 720 ||
                  (box.maxWidth >= 510 && box.maxHeight < 350 && !keyboard);
              final showPhoto = widget.preview != null ||
                  full ||
                  box.maxHeight >= (wide ? 160 : 290);
              return Flex(
                  direction: wide ? Axis.horizontal : Axis.vertical,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (showPhoto)
                      Expanded(flex: wide ? 6 : 4, child: drawing()),
                    if (!full)
                      Expanded(
                          key: const ValueKey('scan-compare-fields'),
                          flex: wide ? 5 : 6,
                          child: SingleChildScrollView(
                              controller: scroll,
                              keyboardDismissBehavior:
                                  ScrollViewKeyboardDismissBehavior.onDrag,
                              padding:
                                  const EdgeInsets.fromLTRB(16, 18, 16, 24),
                              child: Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    widget.fields,
                                    const SizedBox(height: 12),
                                    Wrap(
                                        alignment: WrapAlignment.end,
                                        spacing: 10,
                                        runSpacing: 6,
                                        children: widget.actions)
                                  ])))
                  ]);
            }))));
  }
}
