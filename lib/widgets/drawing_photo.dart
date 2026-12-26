import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

import '../i18n/app_language.dart';
import '../services/android_photo_recovery.dart';
import 'account_session_popup.dart';
import 'local_record_scope.dart';

export '../services/android_photo_recovery.dart' show DrawingTarget;

enum DrawingSource { camera, gallery, files }

/// Only selects a local photo. ISO analysis is a separate, explicit action.
class DrawingPhoto {
  @visibleForTesting
  static ImagePicker? debugPicker;
  static ImagePicker get _picker => debugPicker ?? ImagePicker();

  static bool get mobile =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS);

  static Future<DrawingSource?> chooseSource(BuildContext context) async {
    if (!mobile) return DrawingSource.files;
    return showOwnerBoundBottomSheet<DrawingSource>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(vertical: 10),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            for (final (source, icon, title) in [
              (
                DrawingSource.camera,
                Icons.photo_camera_outlined,
                context.tr(pl: 'Zrób zdjęcie', en: 'Take photo')
              ),
              (
                DrawingSource.gallery,
                Icons.photo_library_outlined,
                context.tr(pl: 'Galeria', en: 'Gallery')
              ),
              (
                DrawingSource.files,
                Icons.folder_open,
                context.tr(pl: 'Pliki', en: 'Files')
              ),
            ])
              ListTile(
                key: ValueKey('drawing-source-${source.name}'),
                leading: Icon(icon),
                title: Text(title),
                onTap: () => Navigator.pop(ctx, source),
              ),
          ]),
        ),
      ),
    );
  }

  static Future<String?> pick(LocalRecordSession session, DrawingTarget target,
      DrawingSource source) async {
    if (source == DrawingSource.files) throw ArgumentError.value(source);
    final owner = await session.captureOwner();
    final camera = source == DrawingSource.camera;
    // Keep fine dimension lines at capture resolution. IsoReferencePhoto
    // enforces byte/pixel limits before decoding the preview, and the AI
    // upload has its own independent size limit.
    final resize = camera && target != DrawingTarget.isoScan;
    final file = await AndroidPhotoRecovery.pick(
        () => _picker.pickImage(
            source: camera ? ImageSource.camera : ImageSource.gallery,
            maxHeight: resize ? 3600 : null,
            maxWidth: resize ? 3600 : null,
            imageQuality: resize ? 92 : null,
            requestFullMetadata: false),
        owner: owner,
        drawingTarget: target);
    owner.requireCurrent();
    return file?.path;
  }

  static bool get androidGallery =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  /// Restoring an existing reading must never become a new scan after
  /// process death. The saved row remains available for another attempt.
  static Future<String?> pickReference(LocalRecordSession session) async {
    session.requireCurrent();
    final file = await AndroidPhotoRecovery.pick(() => _picker.pickImage(
        source: ImageSource.gallery, requestFullMetadata: false));
    session.requireCurrent();
    return file?.path;
  }

  static Future<String?> _lost() async {
    final result = await _picker.retrieveLostData();
    if (result.isEmpty) return null;
    if (result.exception case final error?) throw error;
    if (result.files case final files? when files.length > 1) {
      throw const FormatException('Ambiguous image result');
    }
    return result.file?.path ?? result.files?.singleOrNull?.path;
  }

  /// A terminated activity loses its widget state. Preview only the exact
  /// destination's lost result, and never replace a newer selection.
  static Future<String?> resume(
    BuildContext context,
    LocalRecordSession session,
    DrawingTarget target, {
    required bool Function() available,
    required int maxBytes,
  }) async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return null;
    bool active() =>
        context.mounted &&
        session.isCurrent &&
        (ModalRoute.of(context)?.isCurrent ?? true) &&
        available();
    try {
      if (!await AndroidPhotoRecovery.hasPendingDrawing(target) || !active()) {
        return null;
      }
      final owner = await session.captureOwner();
      if (!active()) return null;
      final path =
          await AndroidPhotoRecovery.recoverDrawing(owner, target, _lost);
      if (path == null || !active()) return null;
      final file = File(path);
      final length = await file.length();
      if (length == 0 || length > maxBytes) throw const FormatException('size');
      final data = await file.readAsBytes();
      if (!context.mounted || !active()) return null;
      final accept = await showOwnerBoundDialog<bool>(
        context: context,
        builder: (ctx) => _RecoveredDrawing(target: target, data: data),
      );
      if (accept != true || !active()) return null;
      if (await file.length() != data.length ||
          await sha256.bind(file.openRead()).first != sha256.convert(data)) {
        throw const FormatException('changed');
      }
      return active() ? path : null;
    } catch (_) {
      if (context.mounted && active()) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(context.tr(
                pl: 'Nie udało się odzyskać zdjęcia. Wybierz je ponownie.',
                en: 'Could not recover the photo. Choose it again.'))));
      }
      return null;
    }
  }
}

class _RecoveredDrawing extends StatelessWidget {
  const _RecoveredDrawing({required this.target, required this.data});
  final DrawingTarget target;
  final Uint8List data;

  @override
  Widget build(BuildContext context) {
    final pid = target == DrawingTarget.pid;
    final title = pid
        ? context.tr(pl: 'Odzyskano zdjęcie P&ID', en: 'Recovered P&ID photo')
        : context.tr(pl: 'Odzyskano zdjęcie ISO', en: 'Recovered ISO photo');
    final height =
        (MediaQuery.sizeOf(context).height * .32).clamp(115.0, 310.0);
    Widget dialog({Widget? preview, bool ready = false, bool failed = false}) =>
        AlertDialog(
          key: const Key('drawing-recovery'),
          insetPadding:
              const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          scrollable: true,
          title: Text(
              failed
                  ? context.tr(
                      pl: 'Nie można otworzyć zdjęcia',
                      en: 'Cannot open the photo')
                  : title,
              style: Theme.of(context)
                  .textTheme
                  .titleMedium
                  ?.copyWith(fontWeight: FontWeight.w700)),
          content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (preview != null) ...[
                  SizedBox(
                      height: height,
                      child: ClipRRect(
                          borderRadius: BorderRadius.circular(8),
                          child:
                              InteractiveViewer(maxScale: 5, child: preview))),
                  const SizedBox(height: 12),
                ],
                Text(failed
                    ? context.tr(
                        pl: 'Wybierz inne zdjęcie lub zrób nowe.',
                        en: 'Choose another photo or take a new one.')
                    : pid
                        ? context.tr(
                            pl: 'Otworzyć ten schemat w czytniku P&ID?',
                            en: 'Open this drawing in the P&ID reader?')
                        : context.tr(
                            pl: 'Zdjęcie trafi do podglądu. Analizę uruchamiasz osobno.',
                            en: 'This opens a preview. You start analysis separately.')),
              ]),
          actions: [
            TextButton(
                key: const Key('drawing-discard'),
                onPressed: () => Navigator.pop(context, false),
                child: Text(failed
                    ? context.tr(pl: 'Zamknij', en: 'Close')
                    : context.tr(pl: 'Pomiń', en: 'Skip'))),
            if (!failed)
              FilledButton(
                  key: const Key('drawing-accept'),
                  onPressed: ready ? () => Navigator.pop(context, true) : null,
                  child: Text(context.tr(pl: 'Użyj zdjęcia', en: 'Use photo'))),
          ],
        );
    return Image(
        image: ResizeImage(MemoryImage(data),
            width: 1300, height: 1300, policy: ResizeImagePolicy.fit),
        fit: BoxFit.contain,
        frameBuilder: (_, child, frame, __) => dialog(
            preview: frame == null
                ? const Center(child: CircularProgressIndicator())
                : child,
            ready: frame != null),
        errorBuilder: (_, __, ___) => dialog(failed: true));
  }
}
