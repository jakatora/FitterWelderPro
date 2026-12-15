import 'dart:ui';

import 'package:cut_list_app/screens/iso_notebook_screen.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('The ISO summary cannot cover the leading 1 of 1500', () {
    const panel = Rect.fromLTWH(0, 266, 184, 110);
    const label = Rect.fromLTWH(170, 278, 36, 18);
    expect(
        isoOverlayObscuresLabels(panel, [label], scale: 1, offset: Offset.zero),
        isTrue);
    expect(
        isoOverlayObscuresLabels(panel, [label],
            scale: 1, offset: const Offset(24, 0)),
        isFalse);
  });

  test('The legend follows painted labels through zoom and pan', () {
    const panel = Rect.fromLTWH(320, 288, 80, 88);
    const label = Rect.fromLTWH(108, 107, 38, 18);
    const shift = Offset(60, 75);
    expect(isoOverlayObscuresLabels(panel, [label], scale: 1, offset: shift),
        isFalse);
    expect(isoOverlayObscuresLabels(panel, [label], scale: 2, offset: shift),
        isTrue);
    expect(isoOverlayObscuresLabels(panel, [], scale: 2, offset: shift),
        isFalse);
  });
}
