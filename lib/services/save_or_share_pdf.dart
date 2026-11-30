import 'dart:io';
import 'dart:ui' show Offset, PlatformDispatcher, Rect;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'write_selected_file.dart';

/// A path is available after a native save or a file-backed share.
class PdfDelivery {
  const PdfDelivery(this.completed, [this.path]);
  final bool completed;
  final String? path;
}

/// Windows writes to the exact destination chosen by the user. A failed or
/// invalidated export cannot truncate a previously saved PDF.
Future<PdfDelivery> saveOrSharePdf(
  Uint8List bytes, {
  required String fileName,
  required String subject,
  required bool english,
  Rect? sharePositionOrigin,
  bool Function()? canDeliver,
}) async {
  bool current() => canDeliver?.call() ?? true;
  const cancelled = PdfDelivery(false);
  if (!current()) return cancelled;
  final clean = p
      .basenameWithoutExtension(fileName)
      .replaceAll(RegExp(r'[<>:"/\\|?*\x00-\x1f]'), '_')
      .trim();
  final name = '${clean.isEmpty ? 'FitterWelder' : clean}.pdf';

  if (!kIsWeb && defaultTargetPlatform == TargetPlatform.windows) {
    final selected = await FilePicker.platform.saveFile(
      dialogTitle: english ? 'Save PDF' : 'Zapisz PDF',
      fileName: name,
      type: FileType.custom,
      allowedExtensions: const ['pdf'],
    );
    if (selected == null || !current()) return cancelled;
    final written =
        await writeSelectedFile(selected, bytes, canDeliver: current);
    return written ? PdfDelivery(true, selected) : cancelled;
  }

  File? file;
  if (!kIsWeb) {
    final dir = await (await getTemporaryDirectory()).createTemp('fwp_pdf_');
    file = await File(p.join(dir.path, name)).writeAsBytes(bytes, flush: true);
    if (!current()) {
      await file.delete();
      await dir.delete();
      return cancelled;
    }
  }
  // iPad requires a nonempty popover origin. Some callers export from a
  // background action without a live button; anchor those to their window.
  final view = PlatformDispatcher.instance.implicitView;
  final bounds =
      view == null ? null : view.physicalSize / view.devicePixelRatio;
  final origin = sharePositionOrigin ??
      (bounds == null || bounds.isEmpty
          ? null
          : Rect.fromCenter(
              center: bounds.center(Offset.zero), width: 1, height: 1));
  final result = await Share.shareXFiles(
    [
      file == null
          ? XFile.fromData(bytes, mimeType: 'application/pdf', name: name)
          : XFile(file.path, mimeType: 'application/pdf', name: name)
    ],
    subject: subject,
    fileNameOverrides: [name],
    sharePositionOrigin: origin,
  );
  return PdfDelivery(result.status == ShareResultStatus.success, file?.path);
}
