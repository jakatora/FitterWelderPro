import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import '../../database/local_record_owner.dart';
import '../../i18n/app_language.dart';
import '../../services/write_selected_file.dart';
import 'pid_sheet_backup.dart';
import '../../widgets/account_session_popup.dart';

Future<PidSheetBackup?> pickPidSheet(
    LocalRecordOwner owner, String title) async {
  owner.requireCurrent();
  final result = await FilePicker.platform.pickFiles(
      dialogTitle: title,
      type: FileType.custom,
      allowedExtensions: const ['zip']);
  owner.requireCurrent();
  if (result == null) return null;
  final picked = result.files.single;
  if (picked.size > PidSheetBackup.maxBytes) throw PidSheetTooLarge();
  if (picked.bytes != null) return PidSheetBackup.open(picked.bytes!, owner);
  final file = await File(picked.path!).open();
  try {
    final length = await file.length();
    if (length > PidSheetBackup.maxBytes) throw PidSheetTooLarge();
    return await PidSheetBackup.open(await file.read(length), owner);
  } finally {
    await file.close();
  }
}

Future<bool> savePidSheet(
    PidSheetBackup snapshot, String title, bool Function() current) async {
  final bytes = await snapshot.pack();
  if (!current()) return false;
  final desktop = Platform.isWindows || Platform.isLinux || Platform.isMacOS;
  final stamp =
      DateTime.now().toIso8601String().substring(0, 19).replaceAll(':', '-');
  final path = await FilePicker.platform.saveFile(
      dialogTitle: title,
      fileName: 'PID_${snapshot.code}_$stamp.zip',
      type: FileType.custom,
      allowedExtensions: const ['zip'],
      bytes: desktop ? null : bytes);
  if (path == null || !current()) return false;
  return !desktop || await writeSelectedFile(path, bytes, canDeliver: current);
}

class PidBackupDialog extends StatelessWidget {
  const PidBackupDialog(
      {super.key, required this.sheet, required this.restore});
  final PidSheetBackup sheet;
  final bool restore;
  @override
  Widget build(BuildContext context) {
    String tr(String pl, String en) => context.tr(pl: pl, en: en);
    final theme = Theme.of(context);
    final caption = restore
        ? tr('Przywróć arkusz', 'Restore sheet')
        : tr('Kopia arkusza', 'Sheet backup');
    final viewLabel = tr('Powiększ rysunek', 'Enlarge drawing');
    void inspect() {
      Navigator.of(context).push(ownerBoundPageRoute<void>(
        builder: (_) => _InspectSheet(sheet: sheet),
      ));
    }

    final details = [
      tr('Elementy: ${sheet.parts} · Opisy: ${sheet.labels}',
          'Items: ${sheet.parts} · Labels: ${sheet.labels}'),
      tr('Dodatkowe zdjęcia: ${sheet.photos}', 'Extra photos: ${sheet.photos}'),
      if (sheet.hasLegend)
        tr('W tym legenda projektu', 'Includes project legend'),
      if (sheet.jobs > 0)
        tr('Dziennik prac i notatki: ${sheet.jobs}',
            'Work log and notes: ${sheet.jobs}'),
      if (sheet.schedules > 0)
        tr('Zestawienia: ${sheet.schedules}', 'Schedules: ${sheet.schedules}'),
      if (sheet.hasRegister) tr('Plik źródłowy DEXPI', 'DEXPI source file'),
    ];
    return AlertDialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      contentPadding: const EdgeInsets.fromLTRB(20, 18, 20, 6),
      actionsPadding: const EdgeInsets.fromLTRB(12, 6, 12, 10),
      content: SizedBox(
          width: 410,
          child: SingleChildScrollView(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                Text(caption, style: theme.textTheme.titleLarge),
                const SizedBox(height: 12),
                InkWell(
                    key: const Key('pid-backup-zoom'),
                    borderRadius: BorderRadius.circular(8),
                    onTap: inspect,
                    child: Row(children: [
                      ClipRRect(
                          borderRadius: BorderRadius.circular(6),
                          child: Image(
                              image: ResizeImage(
                                  MemoryImage(sheet.displayImage),
                                  width: 180,
                                  height: 180,
                                  policy: ResizeImagePolicy.fit),
                              width: 72,
                              height: 66,
                              fit: BoxFit.contain,
                              errorBuilder: (_, __, ___) =>
                                  const Icon(Icons.broken_image_outlined))),
                      const SizedBox(width: 12),
                      Expanded(
                          child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                            Text(sheet.name,
                                style: theme.textTheme.titleMedium),
                            Text('#${sheet.code}',
                                key: const Key('pid-backup-code'),
                                textDirection: TextDirection.ltr,
                                style: theme.textTheme.labelLarge),
                          ])),
                      const SizedBox(width: 4),
                      Icon(Icons.zoom_in,
                          semanticLabel: viewLabel,
                          color: theme.colorScheme.primary),
                    ])),
                const SizedBox(height: 8),
                Text(
                    tr('Sprawdź rewizję na rysunku. Kod identyfikuje arkusz.',
                        'Check the revision on the drawing. The code identifies the sheet.'),
                    style: theme.textTheme.bodySmall),
                const SizedBox(height: 12),
                DecoratedBox(
                    decoration: BoxDecoration(
                        color: theme.colorScheme.secondaryContainer,
                        borderRadius: BorderRadius.circular(12)),
                    child: Padding(
                        padding: const EdgeInsets.all(12),
                        child: Text(
                            restore
                                ? tr(
                                    'Arkusz trafi do zapisanych rysunków. Istniejącego arkusza nie nadpiszemy.',
                                    'The sheet will appear in Saved drawings. Existing sheets stay unchanged.')
                                : tr(
                                    'ZIP zawiera prywatne dane i nie jest szyfrowany. Zapisz go w bezpiecznym miejscu.',
                                    'This ZIP contains private data and is not encrypted. Store it somewhere safe.'),
                            style: theme.textTheme.bodyMedium?.copyWith(
                                color:
                                    theme.colorScheme.onSecondaryContainer)))),
                const SizedBox(height: 10),
                Text(
                    sheet.guest
                        ? tr(
                            'Profil gościa. Kopię można otworzyć w trybie gościa na innym urządzeniu.',
                            'Guest profile. This copy can be opened as a guest on another device.')
                        : tr('Przywracanie tylko na tym koncie.',
                            'Restore only with this account.'),
                    style: theme.textTheme.bodySmall),
                const Divider(height: 24),
                for (final line in details)
                  Padding(
                      padding: const EdgeInsets.only(bottom: 4),
                      child: Text(line, style: theme.textTheme.bodyMedium)),
                const SizedBox(height: 8),
              ]))),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(tr('Anuluj', 'Cancel'))),
        FilledButton(
            key: const Key('pid-backup-confirm'),
            onPressed: () => Navigator.pop(context, true),
            child: Text(restore
                ? tr('Przywróć', 'Restore')
                : tr('Zapisz ZIP', 'Save ZIP'))),
      ],
    );
  }
}

class _InspectSheet extends StatefulWidget {
  const _InspectSheet({required this.sheet});
  final PidSheetBackup sheet;
  @override
  State<_InspectSheet> createState() => _InspectSheetState();
}

class _InspectSheetState extends State<_InspectSheet> {
  final _view = TransformationController();
  @override
  void dispose() {
    _view.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final sheet = widget.sheet;
    return Scaffold(
        key: const Key('pid-backup-inspect'),
        appBar: AppBar(
            title: FittedBox(
                fit: BoxFit.scaleDown,
                child:
                    Text('#${sheet.code}', textDirection: TextDirection.ltr)),
            actions: [
              IconButton(
                  tooltip:
                      context.tr(pl: 'Dopasuj do ekranu', en: 'Fit to screen'),
                  icon: const Icon(Icons.fit_screen),
                  onPressed: () => _view.value = Matrix4.identity())
            ]),
        body: SafeArea(
            child:
                // The confirmation dialog is only a preview. Limit decoded dimensions
                // for very large imports while preserving the original aspect ratio.
                InteractiveViewer(
                    transformationController: _view,
                    maxScale: 16,
                    child: SizedBox.expand(
                        child: Image(
                            image: ResizeImage(MemoryImage(sheet.displayImage),
                                width: 4096,
                                height: 4096,
                                policy: ResizeImagePolicy.fit),
                            fit: BoxFit.contain,
                            semanticLabel: sheet.name,
                            errorBuilder: (_, __, ___) => Center(
                                child: Text(context.tr(
                                    pl: 'Nie można wyświetlić rysunku.',
                                    en: 'Cannot display drawing.'))))))));
  }
}
