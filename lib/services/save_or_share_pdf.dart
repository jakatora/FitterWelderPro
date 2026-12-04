import 'dart:io';
import 'dart:ui' show Offset, PlatformDispatcher, Rect;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show MethodChannel;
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
  final name = _pdfName(fileName);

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

  return sharePdfAttachment(
    bytes,
    fileName: name,
    subject: subject,
    sharePositionOrigin: sharePositionOrigin,
    canDeliver: canDeliver,
  );
}

String _pdfName(String fileName) {
  final clean = p
      .basenameWithoutExtension(fileName)
      .replaceAll(RegExp(r'[<>:"/\\|?*\x00-\x1f]'), '_')
      .trim();
  return '${clean.isEmpty ? 'FitterWelder' : clean}.pdf';
}

/// Share each export from its own file so another job with the same date
/// cannot replace the attachment while the receiving app is reading it.
Future<PdfDelivery> sharePdfAttachment(
  Uint8List bytes, {
  required String fileName,
  required String subject,
  Rect? sharePositionOrigin,
  bool Function()? canDeliver,
}) async {
  bool current() => canDeliver?.call() ?? true;
  const cancelled = PdfDelivery(false);
  if (!current()) return cancelled;
  if (bytes.length < 100)
    throw const FormatException('Incomplete PDF document');
  final name = _pdfName(fileName);
  File? file;
  if (!kIsWeb) {
    var root = await getTemporaryDirectory();
    if (Platform.isAndroid) {
      root = await Directory(p.join(root.path, 'fwp_reports'))
          .create(recursive: true);
    }
    final dir = await root.createTemp('fwp_pdf_');
    file = File(p.join(dir.path, name));
    try {
      await file.writeAsBytes(bytes, flush: true);
      if (await file.length() != bytes.length) {
        throw FileSystemException('Incomplete PDF attachment', file.path);
      }
    } on FileSystemException {
      if (await file.exists()) await file.delete();
      await dir.delete();
      rethrow;
    }
    if (!current()) {
      await file.delete();
      await dir.delete();
      return cancelled;
    }
  }
  if (!kIsWeb && Platform.isAndroid && file != null) {
    // The recipient may open the URI after a newer edition has been shared.
    final selected = await const MethodChannel('fitterwelder/report_pdf')
        .invokeMethod<bool>('share', {'path': file.path, 'subject': subject});
    return PdfDelivery(selected == true, file.path);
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
