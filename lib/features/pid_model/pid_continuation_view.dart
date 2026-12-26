import '../../widgets/workshop_app_bar.dart';
import 'dart:typed_data';
import 'package:crypto/crypto.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show compute;
import 'package:flutter/material.dart';
import '../../database/local_record_owner.dart';
import '../../i18n/app_language.dart';
import 'pid_continuation_summary.dart';
import 'pid_detail_photo.dart' show readPickedPid;
import 'pid_dexpi.dart';
import 'pid_dexpi_render.dart';
import 'pid_engineering_data.dart';
import 'pid_location.dart';
import 'pid_project.dart';
import 'pid_register_view.dart';

typedef _Match = ({
  String key,
  String name,
  DexpiRegisterItem item,
  PidLinkEvidence evidence
});
typedef _File = ({String name, Uint8List bytes});

class PidContinuationView extends StatefulWidget {
  const PidContinuationView(
      {super.key,
      required this.source,
      required this.sourceKey,
      required this.owner});
  final PidDrawingReference source;
  final String sourceKey;
  final LocalRecordOwner owner;
  @override
  State<PidContinuationView> createState() => _PidContinuationViewState();
}

class _PidContinuationViewState extends State<PidContinuationView> {
  final matches = <_Match>[], seen = <String>{};
  final picked = <String, _File>{};
  bool busy = true;
  int checked = 0, unreadable = 0;
  String? checkedName;
  String tr(String p, String e) => context.tr(pl: p, en: e);
  bool get active => mounted && widget.owner.isCurrent;
  @override
  void initState() {
    super.initState();
    readSaved();
  }

  Future<_File?> file(String key) async {
    if (picked.containsKey(key)) return picked[key];
    final cached = await PidStore.xmlFile(key, widget.owner);
    return cached == null ? null : (name: cached.$1, bytes: cached.$2);
  }

  Future<void> check(String key, _File data) async {
    if (seen.contains(key)) return;
    final register = await compute(readDexpiRegister, (data.bytes, data.name));
    if (!active) return;
    final found = matchPidContinuation(widget.source, register,
        sameFile: key == widget.sourceKey);
    setState(() {
      checked++;
      seen.add(key);
      matches.addAll([
        for (final entry in found.entries)
          (
            key: key,
            name: data.name,
            item: register.items[entry.key]!,
            evidence: entry.value
          )
      ]);
    });
  }

  Future<void> readSaved() async {
    try {
      for (final key in await PidStore.xmlFileIds(widget.owner)) {
        if (!active) return;
        final data = await file(key);
        if (data == null) continue;
        try {
          await check(key, data);
        } on FormatException {
          if (active) setState(() => unreadable++);
        }
      }
    } catch (_) {
      if (active) setState(() => unreadable++);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> chooseFile() async {
    if (busy || !active) return;
    setState(() => busy = true);
    try {
      final choice = (await FilePicker.platform.pickFiles(
              type: FileType.custom,
              allowedExtensions: ['xml'],
              withReadStream: true))
          ?.files
          .single;
      if (choice == null || !active) return;
      final bytes = await readPickedPid(choice);
      final digest = sha256.convert(bytes).toString();
      final key = [...seen, widget.sourceKey]
              .where((k) => k == 'xml-$digest' || k == 'register-$digest')
              .firstOrNull ??
          'xml-$digest';
      if (!active) return;
      final data = (name: choice.name, bytes: bytes);
      await check(key, data);
      if (active) {
        setState(() {
          picked[key] = data;
          checkedName = choice.name;
        });
      }
    } catch (_) {
      if (active) setState(() => unreadable++);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> inspect(_Match match) async {
    if (busy || !active) return;
    setState(() => busy = true);
    try {
      final data = await file(match.key);
      if (data == null || !active) return;
      final register =
          await compute(readDexpiRegister, (data.bytes, data.name));
      DexpiSheet? sheet;
      try {
        sheet = await compute(readDexpiSheet, (data.bytes, data.name));
      } on FormatException catch (e) {
        if (e.message != 'dexpiGeometry') rethrow;
      }
      if (!mounted || !widget.owner.isCurrent) return;
      setState(() => busy = false);
      final parts = sheet?.layout.parts;
      final selected = await Navigator.push<String>(
          context,
          MaterialPageRoute(
              builder: (_) => PidRegisterView(
                      name: match.name,
                      register: register,
                      pl: context.language == AppLanguage.pl,
                      hasDrawing: sheet != null,
                      initialId: match.item.id,
                      placed: {
                        for (final p in parts ?? [])
                          if (p.info.drawingReference != null)
                            p.info.drawingReference!.id
                      })));
      if (selected == null || sheet == null || !active) return;
      final p = sheet.layout.parts
          .where((t) => t.info.drawingReference?.id == selected)
          .firstOrNull;
      if (p == null) return;
      setState(() => busy = true);
      final rendered = await renderPidXmlSheet(sheet);
      if (!mounted || !widget.owner.isCurrent) return;
      setState(() => busy = false);
      final box = p.info.evidence ??
          Rect.fromPoints(Offset(p.x1, p.y1), Offset(p.x2, p.y2)).inflate(5);
      await showDialog<void>(
          context: context,
          builder: (_) => PidPartLocation(
              drawing: rendered.drawing,
              region: box,
              title:
                  '${data.name} · ${register.items[selected]?.title ?? selected}'));
    } catch (_) {
      if (active) setState(() => unreadable++);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context).textTheme;
    return Scaffold(
        appBar: workshopAppBar(context,
            title: Text(tr('Drugi koniec rurociągu', 'Other end of the pipe'))),
        body: SafeArea(
            child: Align(
                alignment: Alignment.topCenter,
                child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 760),
                    child:
                        ListView(padding: const EdgeInsets.all(16), children: [
                      Text(widget.source.file, style: theme.labelLarge),
                      const SizedBox(height: 8),
                      PidContinuationSummary(widget.source.continuation!),
                      const Divider(height: 28),
                      if (busy) ...[
                        const LinearProgressIndicator(),
                        const SizedBox(height: 12)
                      ],
                      Text(
                          tr('Sprawdzone arkusze · $checked',
                              'Sheets checked · $checked'),
                          style: theme.titleMedium),
                      if (checkedName != null)
                        Text(checkedName!, style: theme.bodySmall),
                      if (unreadable > 0)
                        Text(tr('Nie udało się odczytać plików · $unreadable',
                            'Files that could not be read · $unreadable')),
                      if (!busy && matches.isEmpty)
                        Padding(
                            padding: const EdgeInsets.only(top: 8),
                            child: Text(tr(
                                'Brak pasującego przejścia w sprawdzonych plikach. Możesz wskazać kolejny arkusz XML.',
                                'No matching connector in the checked files. You can select another XML sheet.'))),
                      for (final m in matches)
                        ListTile(
                            contentPadding: EdgeInsets.zero,
                            title: Text(m.name),
                            subtitle: Text([
                              m.item.info.drawingReference!.continuation!
                                  .number,
                              m.evidence == PidLinkEvidence.project
                                  ? tr('Odwołanie z projektu',
                                      'Project reference')
                                  : tr('Zgodny numer · sprawdź arkusz',
                                      'Number matches · verify sheet'),
                            ].where((s) => s.isNotEmpty).join(' · ')),
                            trailing: const Icon(Icons.chevron_right),
                            onTap: busy ? null : () => inspect(m)),
                      const SizedBox(height: 14),
                      Align(
                          alignment: AlignmentDirectional.centerStart,
                          child: OutlinedButton.icon(
                              onPressed: busy ? null : chooseFile,
                              icon: const Icon(Icons.folder_open),
                              label: Text(tr('Sprawdź inny plik XML',
                                  'Check another XML file'))))
                    ])))));
  }
}
