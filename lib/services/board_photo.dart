import 'dart:math' as math;
import 'dart:ui' as ui;
import 'package:flutter/foundation.dart';
import 'package:image/image.dart' as img;
import 'package:image_picker/image_picker.dart';
import 'android_photo_recovery.dart';

bool get canTakeBoardPhoto => ImagePicker().supportsImageSource(ImageSource.camera);

Future<Uint8List?> takeBoardPhoto() => _pickBoardPhoto(ImageSource.camera);
Future<Uint8List?> pickBoardPhoto() => _pickBoardPhoto(ImageSource.gallery);

Future<Uint8List?> _pickBoardPhoto(ImageSource source) async {
  final file = await AndroidPhotoRecovery.pick(() =>
      ImagePicker().pickImage(source: source, requestFullMetadata: false));
  return file == null ? null : prepareBoardPhoto(file);
}

/// Decode through the platform (including HEIC where supported), apply orientation
/// and encode fresh pixels so the upload contains no camera or location metadata.
Future<Uint8List> prepareBoardPhoto(XFile file) async {
  if (await file.length() > 32 * 1024 * 1024) {
    throw const FormatException('Photo too large');
  }
  final buffer =
      await ui.ImmutableBuffer.fromUint8List(await file.readAsBytes());
  final codec =
      await ui.instantiateImageCodecWithSize(buffer, getTargetSize: (w, h) {
    final scale = math.min(1.0, 1400 / math.max(w, h));
    return ui.TargetImageSize(
        width: math.max(1, (w * scale).round()),
        height: math.max(1, (h * scale).round()));
  });
  try {
    final image = (await codec.getNextFrame()).image;
    try {
      final rgba =
          await image.toByteData(format: ui.ImageByteFormat.rawStraightRgba);
      if (rgba == null) throw const FormatException('Missing pixels');
      return await compute(_jpeg, (
        image.width,
        image.height,
        rgba.buffer.asUint8List(rgba.offsetInBytes, rgba.lengthInBytes)
      ));
    } finally {
      image.dispose();
    }
  } finally {
    codec.dispose();
  }
}

Uint8List _jpeg((int, int, Uint8List) pixels) {
  final image = img.Image.fromBytes(
      width: pixels.$1,
      height: pixels.$2,
      bytes: pixels.$3.buffer,
      bytesOffset: pixels.$3.offsetInBytes,
      numChannels: 4);
  image.backgroundColor = img.ColorRgb8(255, 255, 255);
  for (final quality in [86, 72, 56]) {
    final encoded = img.encodeJpg(image, quality: quality);
    if (encoded.length <= 360000) return encoded;
  }
  final small = img.copyResize(image,
      width: math.max(1, image.width ~/ 2),
      height: math.max(1, image.height ~/ 2));
  final encoded = img.encodeJpg(small, quality: 70);
  if (encoded.length > 360000) throw const FormatException('Photo too large');
  return encoded;
}
