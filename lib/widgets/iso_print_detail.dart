import 'package:flutter/material.dart';
import '../i18n/app_language.dart';

// Emphasise both alternatives equally. If a digit or decimal separator
// is missing, the alignment is unknown, so compare the entire number.
Widget isoReadingLabel(BuildContext context, String value, String other) {
  final aligned = value.length == other.length &&
      value.indexOf('.') == other.indexOf('.');
  const mark = TextStyle(
    fontWeight: FontWeight.w800,
    decoration: TextDecoration.underline,
    decorationThickness: 2,
  );
  return Text.rich(
    TextSpan(children: [
      for (var i = 0; i < value.length; i++)
        TextSpan(
          text: value[i],
          style: !aligned || value[i] != other[i] ? mark : null,
        ),
      const TextSpan(text: ' mm'),
    ]),
    semanticsLabel: context.tr(pl: 'Wpisz $value mm', en: 'Enter $value mm'),
  );
}

/// Magnifies source pixels, including their original shadows and ink.
/// Rotating this view never changes the coordinates saved with the scan.
Widget isoPrintDetail({
  required ImageProvider source,
  required Size original,
  required Rect crop,
  required Size size,
  required double angle,
  required int rotation,
}) =>
    FittedBox(
      child: RotatedBox(
        quarterTurns: rotation,
        child: ClipRect(
          child: Transform.rotate(
            angle: angle,
            child: SizedBox.fromSize(
              size: size,
              child: Stack(clipBehavior: Clip.none, children: [
                Positioned(
                  left: size.width / 2 - crop.center.dx,
                  top: size.height / 2 - crop.center.dy,
                  width: original.width,
                  height: original.height,
                  child: Image(
                      image: source,
                      fit: BoxFit.fill,
                      excludeFromSemantics: true),
                ),
              ]),
            ),
          ),
        ),
      ),
    );
