import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import '../database/iso_drawing_dao.dart';
import '../database/local_record_owner.dart';
import '../i18n/app_language.dart';
import '../services/android_photo_recovery.dart';
import '../services/heat_photo_capture.dart';
import '../services/heat_photo_storage.dart';
import '../widgets/account_session_popup.dart';
import '../widgets/heat_photo_source_buttons.dart';

/// One private reference for the entire drawing. Never infer a segment
/// from its position in the list (R1 may change after an undo).
class IsoSitePhoto extends StatefulWidget {
  const IsoSitePhoto({super.key, required this.drawing, required this.owner});
  final IsoDrawingRecord drawing;
  final LocalRecordOwner owner;
  @override
  State<IsoSitePhoto> createState() => _IsoSitePhotoState();
}

class _IsoSitePhotoState extends State<IsoSitePhoto> {
  String? _preview;
  Uint8List? _selectedBytes;
  String? _error;
  bool _ready = false;
  bool _busy = true;
  bool _saving = false;
  bool _missing = false;
  bool get _active => mounted && widget.owner.isCurrent;
  String get _destination => '${widget.drawing.id}:${widget.drawing.createdAt}';
  String? get _old => widget.drawing.sitePhotoPath;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final path = _old;
    if (path != null) {
      try {
        final root = await heatPhotosDirectory();
        final file = File(path);
        _ready = p.equals(p.dirname(path), root.path) &&
            await file.exists() &&
            p.equals(p.dirname(await file.resolveSymbolicLinks()),
                await root.resolveSymbolicLinks());
      } catch (_) {
        _ready = false;
      }
      _missing = !_ready;
    }
    if (!_active) return;
    try {
      final result = await AndroidPhotoRecovery.recoverIsoPhoto(
          widget.owner, _destination, HeatPhotoPicker.instance.retrieveLost);
      if (result != null && _active) await _previewFile(result);
    } catch (_) {
      if (mounted && _active) {
        _error = context.tr(
            pl: 'Nie udało się odzyskać zdjęcia. Wybierz je ponownie.',
            en: 'Photo recovery failed. Select it again.');
      }
    } finally {
      if (_active) setState(() => _busy = false);
    }
  }

  // Do not let a broken selection replace a usable reference.
  Future<void> _previewFile(String path) async {
    final length = await File(path).length();
    if (length <= 0 || length > 25 * 1024 * 1024) throw const FormatException();
    final bytes = await File(path).readAsBytes();
    if (bytes.length != length) throw const FormatException();
    final data = await ui.ImmutableBuffer.fromUint8List(bytes);
    try {
      final info = await ui.ImageDescriptor.encoded(data);
      try {
        if (info.width * info.height > 64000000) throw const FormatException();
        final codec =
            await info.instantiateCodec(targetWidth: 96, targetHeight: 96);
        try {
          (await codec.getNextFrame()).image.dispose();
        } finally {
          codec.dispose();
        }
      } finally {
        info.dispose();
      }
    } finally {
      data.dispose();
    }
    if (_active) {
      setState(() {
        _preview = path;
        _selectedBytes = bytes;
      });
    }
  }

  Future<void> _pick(HeatPhotoSource source) async {
    if (_busy || !_active) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final path = await AndroidPhotoRecovery.pick(
          () => HeatPhotoPicker.instance.pick(source),
          owner: widget.owner,
          isoDrawing: _destination);
      if (path != null && _active) await _previewFile(path);
    } on PlatformException catch (e) {
      if (mounted && _active) {
        _error = e.code == 'camera_access_denied'
            ? context.tr(
                pl: 'Brak dostępu do aparatu. Wybierz zdjęcie z galerii.',
                en: 'Camera permission denied. Choose from the gallery.')
            : context.tr(
                pl: 'Nie udało się pobrać zdjęcia. Spróbuj ponownie.',
                en: 'Could not get the photo. Try again.');
      }
    } catch (_) {
      if (mounted && _active) {
        _error = context.tr(
            pl: 'Wybierz czytelne zdjęcie do 25 MB i 64 Mpx.',
            en: 'Choose a readable photo up to 25 MB and 64 MP.');
      }
    } finally {
      if (_active) setState(() => _busy = false);
    }
  }

  Future<void> _commit({bool remove = false}) async {
    if (!_active || _busy) return;
    if (remove) {
      final yes = await showOwnerBoundDialog<bool>(
          context: context,
          builder: (d) => AlertDialog(
                  scrollable: true,
                  title: Text(d.tr(
                      pl: 'Usunąć zdjęcie ze szkicu?',
                      en: 'Remove the photo from this sketch?')),
                  content: Text(d.tr(
                      pl: 'Oryginał w galerii pozostanie bez zmian.',
                      en: 'The gallery original will stay intact.')),
                  actions: [
                    TextButton(
                        onPressed: () => Navigator.pop(d, false),
                        child: Text(d.tr(pl: 'Anuluj', en: 'Cancel'))),
                    FilledButton(
                        key: const ValueKey('site-delete-confirm'),
                        onPressed: () => Navigator.pop(d, true),
                        child: Text(d.tr(pl: 'Usuń', en: 'Remove')))
                  ]));
      if (yes != true || !_active) return;
    }
    setState(() {
      _saving = true;
      _busy = true;
      _error = null;
    });
    String? copy;
    try {
      if (!remove) {
        copy = await persistPickedHeatPhoto(_preview!, independentCopy: true);
        if (!_active) return;
        // A picker cache can be replaced while the preview is open.
        if (await File(copy).length() != _selectedBytes!.length ||
            !listEquals(await File(copy).readAsBytes(), _selectedBytes)) {
          throw StateError('Selected file changed');
        }
        if (!_active) return;
      }
      final dao = IsoDrawingDao(owner: () async => widget.owner);
      await dao.setSitePhoto(widget.drawing, copy);
      copy = null;
      if (mounted && _active) Navigator.pop(context, !remove);
    } catch (_) {
      if (mounted && _active) {
        _error = context.tr(
            pl: 'Nie zapisano zmiany. Otwórz zdjęcie ponownie i spróbuj jeszcze raz.',
            en: 'Change not saved. Reopen the photo and try again.');
      }
    } finally {
      if (copy != null) await deleteUnusedHeatPhoto(copy);
      if (_active) {
        setState(() {
          _saving = false;
          _busy = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final path = _preview ?? (_ready ? _old : null);
    final missing = context.tr(
        pl: 'Zdjęcie niedostępne. Wybierz je ponownie.',
        en: 'Photo unavailable. Select it again.');
    return PopScope(
        canPop: !_saving,
        child: SafeArea(
            child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(children: [
                        Expanded(
                            child: Text(
                                context.tr(
                                    pl: 'Zdjęcie miejsca', en: 'Site photo'),
                                style: Theme.of(context).textTheme.titleLarge)),
                        IconButton(
                            key: const ValueKey('site-close'),
                            tooltip: MaterialLocalizations.of(context)
                                .closeButtonTooltip,
                            onPressed:
                                _saving ? null : () => Navigator.pop(context),
                            icon: const Icon(Icons.close))
                      ]),
                      if (widget.drawing.name.trim().isNotEmpty)
                        Text(widget.drawing.name,
                            style: TextStyle(
                                color: cs.primary,
                                fontWeight: FontWeight.w700)),
                      const SizedBox(height: 8),
                      Text(context.tr(
                          pl: 'Tylko w tym szkicu i jego kopii zapasowej. Zdjęcie nie trafi do PDF ani na tablicę.',
                          en: 'Only in this sketch and its backup. The photo stays out of the PDF and community feed.')),
                      const SizedBox(height: 12),
                      if (_busy) const LinearProgressIndicator(),
                      if (_missing && path == null)
                        Text(missing, style: TextStyle(color: cs.error)),
                      if (path != null)
                        ClipRRect(
                            borderRadius: BorderRadius.circular(14),
                            child: ColoredBox(
                                color: cs.surfaceContainerHighest,
                                child: SizedBox(
                                    height:
                                        MediaQuery.sizeOf(context).height * .33,
                                    child: InteractiveViewer(
                                        key: ValueKey(path),
                                        maxScale: 6,
                                        child: Image(
                                            image: ResizeImage(
                                                _preview == null
                                                    ? FileImage(File(path))
                                                    : MemoryImage(
                                                            _selectedBytes!)
                                                        as ImageProvider,
                                                width: 1600,
                                                height: 1600,
                                                policy: ResizeImagePolicy.fit),
                                            fit: BoxFit.contain,
                                            semanticLabel: context.tr(
                                                pl: 'Widok miejsca montażu',
                                                en: 'Assembly site'),
                                            errorBuilder: (_, __, ___) =>
                                                Center(
                                                    child: Text(missing))))))),
                      if (_error != null)
                        Padding(
                            padding: const EdgeInsets.symmetric(vertical: 8),
                            child: Text(_error!,
                                style: TextStyle(color: cs.error))),
                      const SizedBox(height: 12),
                      if (_preview != null) ...[
                        FilledButton(
                            key: const ValueKey('site-save'),
                            onPressed: _busy ? null : () => _commit(),
                            child: Text(_old == null
                                ? context.tr(
                                    pl: 'Zapisz zdjęcie', en: 'Save photo')
                                : context.tr(
                                    pl: 'Zastąp zdjęcie',
                                    en: 'Replace photo'))),
                        TextButton(
                            key: const ValueKey('site-cancel'),
                            onPressed: _busy
                                ? null
                                : () => setState(() {
                                      _preview = null;
                                      _selectedBytes = null;
                                      _error = null;
                                    }),
                            child: Text(context.tr(pl: 'Anuluj', en: 'Cancel')))
                      ] else ...[
                        if (_old != null)
                          Text(
                              context.tr(
                                  pl: 'Zmień zdjęcie', en: 'Change photo'),
                              style: Theme.of(context).textTheme.titleSmall),
                        for (final src in currentHeatPhotoSources())
                          Padding(
                              padding: const EdgeInsets.only(top: 6),
                              child: OutlinedButton.icon(
                                  key: ValueKey('site-${src.name}'),
                                  style: OutlinedButton.styleFrom(
                                      minimumSize: const Size(0, 52)),
                                  onPressed: _busy ? null : () => _pick(src),
                                  icon: Icon(heatPhotoSourceIcon(src)),
                                  label: Text(
                                      heatPhotoSourceLabel(context, src)))),
                        if (_old != null)
                          TextButton.icon(
                              key: const ValueKey('site-remove'),
                              onPressed:
                                  _busy ? null : () => _commit(remove: true),
                              style: TextButton.styleFrom(
                                  foregroundColor: cs.error),
                              icon: const Icon(Icons.delete_outline),
                              label: Text(context.tr(
                                  pl: 'Usuń ze szkicu',
                                  en: 'Remove from sketch')))
                      ]
                    ]))));
  }
}
