import 'package:flutter/material.dart';

import '../i18n/app_language.dart';
import '../services/board_post_draft.dart';
import 'workshop_app_bar.dart';
import 'workspace_body.dart';

/// No publishing actions are available until the author reviews the
/// recoverable parts and explicitly chooses what to keep on this device.
class BoardDraftRecovery extends StatefulWidget {
  const BoardDraftRecovery({
    super.key,
    required this.draft,
    required this.onRecover,
    required this.onPhotoError,
    required this.onDelete,
    required this.onReload,
    required this.busy,
    required this.failed,
  });
  final DamagedBoardDraft draft;
  final VoidCallback onRecover, onDelete, onReload, onPhotoError;
  final bool busy, failed;

  @override
  State<BoardDraftRecovery> createState() => _BoardDraftRecoveryState();
}

class _BoardDraftRecoveryState extends State<BoardDraftRecovery> {
  bool confirming = false;

  @override
  Widget build(BuildContext context) {
    final tr = context.tr;
    final draft = widget.draft;
    final colors = Theme.of(context).colorScheme;
    final hasText = draft.text.trim().isNotEmpty;
    final hasPhoto = draft.photo != null;
    final title = tr(pl: 'Odzyskaj szkic', en: 'Recover draft');
    final detail = !draft.canRecover
        ? tr(
            pl:
                'Nie udało się odczytać szkicu. Możesz go zostawić lub usunąć i zacząć nowy wpis.',
            en:
                'This draft could not be read. You can leave it on this device or delete it to start a new post.')
        : tr(
            pl: 'Szkic jest uszkodzony. Zapis zastąpi go tylko tym, co widać poniżej. Nic nie zostanie opublikowane.',
            en: 'The draft is damaged. Saving replaces it with only what you see below. Nothing will be published.');
    return PopScope(
      canPop: !widget.busy,
      child: Scaffold(
        appBar: workshopAppBar(context, title: Text(title)),
        body: SafeArea(
          child: WorkspaceBody(
            maxWidth: 620,
            child: ListView(
              padding: const EdgeInsets.all(20),
              children: [
                if (widget.failed) ...[
                  Semantics(
                      liveRegion: true,
                      child: Text(
                        tr(
                            pl: 'Nie udało się zmienić szkicu. Wczytaj bieżącą wersję.',
                            en: 'Could not change the draft. Reload the current version.'),
                        style: TextStyle(color: colors.error),
                      )),
                  const SizedBox(height: 16),
                  FilledButton.icon(
                      onPressed: widget.busy ? null : widget.onReload,
                      icon: const Icon(Icons.refresh),
                      label:
                          Text(tr(pl: 'Wczytaj ponownie', en: 'Reload draft'))),
                ] else if (confirming) ...[
                  Text(
                      tr(
                          pl: 'Usunąć uszkodzony szkic?',
                          en: 'Delete the damaged draft?'),
                      style: Theme.of(context).textTheme.titleLarge),
                  const SizedBox(height: 12),
                  Text(tr(
                      pl: 'Szkic zniknie z tego urządzenia. Tej czynności nie można cofnąć.',
                      en: 'This will remove the draft from this device. This cannot be undone.')),
                  const SizedBox(height: 24),
                  FilledButton(
                      onPressed: widget.busy
                          ? null
                          : () => setState(() => confirming = false),
                      child: Text(tr(pl: 'Anuluj', en: 'Cancel'))),
                  const SizedBox(height: 8),
                  TextButton(
                      onPressed: widget.busy ? null : widget.onDelete,
                      child: Text(
                          tr(pl: 'Usuń bezpowrotnie', en: 'Delete permanently'),
                          style: TextStyle(color: colors.error))),
                ] else ...[
                  Text(detail),
                  if (draft.canRecover) ...[
                    const SizedBox(height: 20),
                    Text(
                        hasText && hasPhoto
                            ? tr(pl: 'Tekst i zdjęcie', en: 'Text and photo')
                            : hasText
                                ? tr(pl: 'Tylko tekst', en: 'Text only')
                                : tr(pl: 'Tylko zdjęcie', en: 'Photo only'),
                        style: Theme.of(context).textTheme.titleMedium),
                    const SizedBox(height: 8),
                    if (hasText)
                      Container(
                        padding: const EdgeInsets.all(14),
                        decoration: BoxDecoration(
                            color: colors.surfaceContainerHighest,
                            borderRadius: BorderRadius.circular(12)),
                        child: SelectableText(draft.text,
                            style: TextStyle(color: colors.onSurface)),
                      ),
                    if (hasPhoto) ...[
                      const SizedBox(height: 12),
                      Image.memory(draft.photo!,
                          height: 180,
                          fit: BoxFit.contain, errorBuilder: (_, __, ___) {
                        WidgetsBinding.instance.addPostFrameCallback((_) {
                          if (mounted) widget.onPhotoError();
                        });
                        return const SizedBox.shrink();
                      }),
                    ],
                    const SizedBox(height: 20),
                    FilledButton.icon(
                        onPressed: widget.busy ? null : widget.onRecover,
                        icon: const Icon(Icons.save_outlined),
                        label: Text(tr(pl: 'Zapisz szkic', en: 'Save draft'))),
                  ],
                  const SizedBox(height: 8),
                  OutlinedButton(
                      onPressed: widget.busy
                          ? null
                          : () => Navigator.maybePop(context),
                      child: Text(
                          tr(pl: 'Zostaw bez zmian', en: 'Leave unchanged'))),
                  const SizedBox(height: 8),
                  TextButton(
                      onPressed: widget.busy
                          ? null
                          : () => setState(() => confirming = true),
                      child: Text(tr(pl: 'Usuń szkic', en: 'Delete draft'),
                          style: TextStyle(color: colors.error))),
                ],
                if (widget.busy) const LinearProgressIndicator(),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
