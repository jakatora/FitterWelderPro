import 'dart:typed_data';
import 'package:flutter/material.dart';
import '../i18n/app_language.dart';
import '../widgets/workshop_app_bar.dart';
import '../widgets/account_session_popup.dart';

/// The sender sees the exact re-encoded JPEG and sanitized message before
/// each attempt. A separate admin action removes only the image.
class PrivatePhotoPreview extends StatefulWidget {
  const PrivatePhotoPreview(
      {super.key, required this.data, required this.text, this.admin = false});
  final Uint8List data;
  final String text;
  final bool admin;
  @override
  State<PrivatePhotoPreview> createState() => _PreviewState();
}

class _PreviewState extends State<PrivatePhotoPreview> {
  late final provider = MemoryImage(widget.data);
  bool ready = false;
  final zoom = TransformationController();
  @override
  void dispose() {
    zoom.dispose();
    provider.evict();
    super.dispose();
  }

  Future<void> remove() async {
    final yes = await showOwnerBoundDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
                scrollable: true,
                title: Text(ctx.tr(
                    pl: 'Usunąć zdjęcie z serwera?',
                    en: 'Delete the server photo?')),
                content: Text(ctx.tr(
                    pl: 'Treść zgłoszenia zostanie. Zdjęcia nie można odzyskać.',
                    en: 'The report text will remain. The photo cannot be recovered.')),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(ctx, false),
                      child: Text(ctx.tr(pl: 'Anuluj', en: 'Cancel'))),
                  FilledButton(
                      onPressed: () => Navigator.pop(ctx, true),
                      child:
                          Text(ctx.tr(pl: 'Usuń zdjęcie', en: 'Delete photo')))
                ]));
    if (yes == true && mounted) Navigator.of(context).pop(true);
  }

  @override
  Widget build(BuildContext context) {
    final tr = context.tr;
    final theme = Theme.of(context);
    return Scaffold(
        appBar: workshopAppBar(context,
            title: Text(tr(pl: 'Prywatne zdjęcie', en: 'Private photo')),
            actions: [
              IconButton(
                  onPressed: () => zoom.value = Matrix4.identity(),
                  tooltip: tr(pl: 'Całe zdjęcie', en: 'Fit photo'),
                  icon: const Icon(Icons.fit_screen_outlined))
            ]),
        body: SafeArea(child: LayoutBuilder(builder: (context, box) {
          final wide = box.maxWidth >= 720 || box.maxHeight < 360;
          return Flex(
              direction: wide ? Axis.horizontal : Axis.vertical,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(
                    flex: wide ? 6 : 4,
                    child: ColoredBox(
                        color: theme.colorScheme.surfaceContainerLow,
                        child: InteractiveViewer(
                            transformationController: zoom,
                            maxScale: 10,
                            child: Image(
                                image: provider,
                                fit: BoxFit.contain,
                                frameBuilder: (_, child, frame, sync) {
                                  if (frame != null && !ready) {
                                    WidgetsBinding.instance
                                        .addPostFrameCallback((_) {
                                      if (mounted && !ready) {
                                        setState(() => ready = true);
                                      }
                                    });
                                  }
                                  return child;
                                },
                                errorBuilder: (_, e, s) => Center(
                                    child: Text(tr(
                                        pl: 'Nie można odczytać zdjęcia.',
                                        en: 'Cannot open the photo.'))))))),
                Expanded(
                    flex: wide ? 5 : 6,
                    child: SingleChildScrollView(
                        padding: const EdgeInsets.all(16),
                        child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Text(
                                  tr(pl: 'Treść zgłoszenia', en: 'Report text'),
                                  style: theme.textTheme.titleMedium),
                              const SizedBox(height: 6),
                              Text(widget.text,
                                  key: const Key('private-photo-text')),
                              const SizedBox(height: 14),
                              if (!widget.admin) ...[
                                Text(tr(
                                    pl: 'Zdjęcie zobaczy administrator. E-mail zawiera tylko opis. Zdjęcie i opis pozostaną na serwerze do 180 dni.',
                                    en: 'Only the admin can view the photo. Email contains the text only. Both stay on the server for up to 180 days.')),
                                const SizedBox(height: 10),
                                Text(
                                    tr(
                                        pl:
                                            'Sprawdź, czy w kadrze nie ma twarzy, nazw klientów ani poufnych danych. Usuwamy metadane, ale napisy na zdjęciu pozostają.',
                                        en:
                                            'Check for faces, client names and confidential details. Metadata is removed, but visible text stays in the photo.'),
                                    style: theme.textTheme.bodyMedium?.copyWith(
                                        fontWeight: FontWeight.w600)),
                                const SizedBox(height: 10),
                                Text(tr(
                                    pl: 'Bez potwierdzenia odbioru kopia czeka na urządzeniu na ponowienie lub usunięcie.',
                                    en: 'Without a receipt, a local copy waits for you to retry or delete it.')),
                              ],
                              const SizedBox(height: 14),
                              if (widget.admin)
                                OutlinedButton.icon(
                                    onPressed: remove,
                                    icon: const Icon(Icons.delete_outline),
                                    label: Text(tr(
                                        pl: 'Usuń zdjęcie',
                                        en: 'Delete photo')))
                              else
                                FilledButton(
                                    key: const Key('private-photo-send'),
                                    onPressed: ready
                                        ? () => Navigator.pop(context, true)
                                        : null,
                                    child: Text(tr(
                                        pl: 'Wyślij ze zdjęciem',
                                        en: 'Send with photo'))),
                              TextButton(
                                  onPressed: () =>
                                      Navigator.pop(context, false),
                                  child: Text(tr(pl: 'Wróć', en: 'Back')))
                            ])))
              ]);
        })));
  }
}
