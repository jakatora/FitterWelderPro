import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'dart:typed_data';
import 'package:path/path.dart' as p;
import 'package:uuid/uuid.dart';

import '../i18n/app_language.dart';
import '../services/heat_photo_storage.dart';
import '../services/iso_scanner_ai.dart';
import 'scan_photo_comparison.dart';

/// Snapshot what the user actually compared. The gallery file may be temporary
/// or may change while this screen is open. No archive file before approval.
class IsoReferencePhoto {
  IsoReferencePhoto._(this._bytes, this._extension);
  final Uint8List _bytes;
  // The viewer, request and archived file must describe the same selection.
  Uint8List get bytes => _bytes.asUnmodifiableView();
  bool sameBytes(IsoReferencePhoto other) {
    if (_bytes.length != other._bytes.length) return false;
    for (var i = 0; i < _bytes.length; i++) {
      if (_bytes[i] != other._bytes[i]) return false;
    }
    return true;
  }
  final String _extension;
  static const maxBytes = 25 * 1024 * 1024;
  late final ImageProvider preview = ResizeImage(MemoryImage(_bytes),
      width: 2048, height: 2048, policy: ResizeImagePolicy.fit);

  static Future<IsoReferencePhoto> read(String path) async {
    final extension = p.extension(path).toLowerCase();
    if (!const {'.jpg', '.jpeg', '.png', '.webp', '.gif', '.heic', '.heif'}
        .contains(extension)) {
      throw const FormatException();
    }
    final file = File(path);
    final size = await file.length();
    if (size > maxBytes) throw const FormatException('size');
    if (size == 0) throw const FormatException();
    final data = BytesBuilder(copy: false);
    await for (final block in file.openRead(0, size)) {
      data.add(block);
    }
    final bytes = data.takeBytes();
    if (bytes.length != size) throw const FormatException();
    final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
    try {
      final image = await ui.ImageDescriptor.encoded(buffer);
      try {
        if (image.width * image.height > 64000000) {
          throw const FormatException('size');
        }
        final codec =
            await image.instantiateCodec(targetWidth: 1, targetHeight: 1);
        try {
          if (codec.frameCount != 1) throw const FormatException();
          // A valid header alone does not guarantee a decodable photo.
          final frame = await codec.getNextFrame();
          frame.image.dispose();
        } finally {
          codec.dispose();
        }
      } finally {
        image.dispose();
      }
    } finally {
      buffer.dispose();
    }
    return IsoReferencePhoto._(bytes, extension);
  }

  Future<String> saveCopy() async {
    final dir = await heatPhotosDirectory();
    await dir.create(recursive: true);
    final file = File(p.join(dir.path, '${const Uuid().v4()}$_extension'));
    try {
      await file.writeAsBytes(_bytes, flush: true);
      return file.path;
    } catch (_) {
      await deleteUnusedHeatPhoto(file.path);
      rethrow;
    }
  }
}

class ConfirmIsoPhoto extends StatefulWidget {
  const ConfirmIsoPhoto(
      {super.key,
      required this.photo,
      required this.header,
      required this.name});
  final IsoReferencePhoto photo;
  final AiTitleBlock header;
  final String name;
  @override
  State<ConfirmIsoPhoto> createState() => _ConfirmIsoPhotoState();
}

class _ConfirmIsoPhotoState extends State<ConfirmIsoPhoto> {
  bool matches = false;
  @override
  Widget build(BuildContext context) {
    String tr(String pl, String en) => context.tr(pl: pl, en: en);
    final header = widget.header;
    final theme = Theme.of(context);
    final details = [
      if (header.drawingNumber != null) header.drawingNumber!,
      if (header.sheet != null)
        tr('Arkusz ${header.sheet}', 'Sheet ${header.sheet}'),
      if (header.revision != null)
        tr('Rew. ${header.revision}', 'Rev. ${header.revision}'),
    ];
    return ScanPhotoComparison(
        title: tr('Porównaj arkusz', 'Check sheet'),
        preview: widget.photo.preview,
        fields:
            Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text(tr('Zapisany odczyt', 'Saved reading'),
              style: theme.textTheme.labelLarge
                  ?.copyWith(color: theme.colorScheme.primary)),
          const SizedBox(height: 4),
          Text(header.lineNumber ?? widget.name,
              style: theme.textTheme.titleMedium),
          if (details.isNotEmpty)
            Text(details.join(' · '), style: theme.textTheme.bodyLarge),
          const SizedBox(height: 10),
          Text(tr(
              'Sprawdź numer linii, arkusz i rewizję. Zdjęcie zostanie na urządzeniu. Wymiary się nie zmienią.',
              'Check the line, sheet and revision. The photo stays on this device. Dimensions stay unchanged.')),
          const SizedBox(height: 10),
          CheckboxListTile(
            key: const Key('iso-sheet-match'),
            contentPadding: EdgeInsets.zero,
            controlAffinity: ListTileControlAffinity.leading,
            value: matches,
            onChanged: (v) => setState(() => matches = v ?? false),
            title: Text(
                tr('To ten sam arkusz i rewizja', 'Same sheet and revision')),
          )
        ]),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(tr('Anuluj', 'Cancel'))),
          FilledButton(
              key: const Key('iso-link-photo'),
              onPressed: matches ? () => Navigator.pop(context, true) : null,
              child: Text(tr('Połącz zdjęcie', 'Link photo')))
        ]);
  }
}
