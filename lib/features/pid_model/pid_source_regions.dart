import 'package:flutter/material.dart';
import '../../database/local_record_owner.dart';
import '../../i18n/app_language.dart';
import 'pid_detail_photo.dart';
import 'pid_location.dart';
import 'pid_photo_text.dart';
import 'pid_project.dart';
import 'pid_reader.dart';

class PidSourceRegions extends StatefulWidget {
  const PidSourceRegions(
      {super.key,
      required this.id,
      required this.drawing,
      required this.owner,
      required this.preview});
  final String id;
  final PidDrawing drawing;
  final LocalRecordOwner owner;
  final Widget Function(Rect area, BoxConstraints bounds) preview;
  @override
  State<PidSourceRegions> createState() => _PidSourceRegionsState();
}

class _PidSourceRegionsState extends State<PidSourceRegions> {
  List<Rect> custom = [];
  bool working = false;
  String? error;
  String tr(String pl, String en) => context.tr(pl: pl, en: en);
  bool get officialPhoto => widget.id == '$reviewedSheetHash-sheet-v1';

  @override
  void initState() {
    super.initState();
    refresh();
  }

  Future<void> refresh() async {
    try {
      final areas = await PidStore.sourceRegions(widget.id, widget.owner);
      if (mounted) {
        setState(() {
          custom = areas;
          error = null;
        });
      }
    } catch (_) {
      if (mounted) setState(() => error = 'load');
    }
  }

  Future<void> mark() async {
    final result = await showDialog<Rect>(
        context: context,
        builder: (_) => PidPhotoText(
            data: widget.drawing.displayImage,
            turns: 0,
            selectRegionOnly: true,
            selectionTitle: tr('Nieczytelne miejsce', 'Unreadable area'),
            selectionHint: tr(
                'Obrysuj fragment arkusza, dla którego potrzebujesz wyraźniejszego zdjęcia.',
                'Drag around the part of the sheet you need a clearer photo of.')));
    if (result == null || !mounted) return;
    await change(() => PidStore.addSourceRegion(widget.id, result, widget.owner));
  }

  Future<void> change(Future<void> Function() write) async {
    if (working) return;
    setState(() => working = true);
    try {
      await write();
      await refresh();
    } catch (_) {
      if (mounted) setState(() => error = 'save');
    } finally {
      if (mounted) setState(() => working = false);
    }
  }

  Future<void> remove(Rect area) async {
    final confirm = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
                title: Text(tr('Usunąć oznaczenie?', 'Remove area?')),
                content: Text(tr('Usunięte zostanie oznaczenie i przypisane do niego zbliżenie.',
                    'This removes the marked area and its attached close-up.')),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(ctx), child: Text(tr('Anuluj', 'Cancel'))),
                  TextButton(
                      onPressed: () => Navigator.pop(ctx, true),
                      child: Text(tr('Usuń oznaczenie', 'Remove area')))
                ]));
    if (confirm == true && mounted) {
      await change(() => PidStore.removeSourceRegion(widget.id, area, widget.owner));
    }
  }

  Widget entry(String key, Rect unit, String name, String description, {bool editable = false}) {
    final area = Rect.fromLTRB(unit.left * widget.drawing.width, unit.top * widget.drawing.height,
        unit.right * widget.drawing.width, unit.bottom * widget.drawing.height);
    void locate() => showDialog<void>(
        context: context,
        builder: (_) =>
            PidPartLocation(drawing: widget.drawing, region: area, title: name, area: true));
    return Padding(
        key: ValueKey(key),
        padding: const EdgeInsets.only(top: 6, bottom: 8),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          ListTile(
              contentPadding: EdgeInsets.zero,
              onTap: locate,
              leading: SizedBox(
                  width: 64,
                  height: 50,
                  child: LayoutBuilder(builder: (_, bounds) => widget.preview(area, bounds))),
              title: Text(name),
              subtitle: description.isEmpty ? null : Text(description),
              trailing: const Icon(Icons.my_location, size: 20)),
          Wrap(crossAxisAlignment: WrapCrossAlignment.center, children: [
            PidDetailPhoto.area(
                projectId: widget.id,
                owner: widget.owner,
                area: key,
                originalPreview: (bounds) => widget.preview(area, bounds)),
            if (editable)
              IconButton(
                  tooltip: tr('Usuń oznaczenie', 'Remove area'),
                  onPressed: working ? null : () => remove(unit),
                  icon: const Icon(Icons.delete_outline, size: 18))
          ])
        ]));
  }

  @override
  Widget build(BuildContext context) {
    final count = custom.length + (officialPhoto ? 2 : 0);
    return ExpansionTile(
        tilePadding: EdgeInsets.zero,
        leading: const Icon(Icons.crop_free),
        title: Text(count == 0
            ? tr('Fragmenty do uzupełnienia', 'Areas needing another photo')
            : tr('Fragmenty do uzupełnienia ($count)', 'Areas needing another photo ($count)')),
        children: [
          if (officialPhoto) ...[
            entry(
                'overlapping-sheet',
                const Rect.fromLTRB(.86, .031, .998, .55),
                tr('Prawy górny róg', 'Upper right corner'),
                tr('Druga kartka zasłania część instalacji przy sekcji wentylatorowej.',
                    'Another sheet covers part of the installation beside the fan section.')),
            entry(
                'lower-edge',
                const Rect.fromLTRB(.13, .899, .36, 1),
                tr('Dolna krawędź pod WT1', 'Lower edge below WT1'),
                tr('Przewody dochodzą do krawędzi zdjęcia. Dalszy przebieg jest poza kadrem.',
                    'Pipes reach the edge of the photo. Their continuation is outside the frame.')),
          ],
          for (final (i, area) in custom.indexed)
            entry(PidStore.sourceRegionKey(area), area,
                tr('Twoje oznaczenie ${i + 1}', 'Marked area ${i + 1}'), '',
                editable: true),
          Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                  onPressed: working ? null : mark,
                  icon: const Icon(Icons.add_location_alt_outlined),
                  label: Text(tr('Zaznacz nieczytelne miejsce', 'Mark an unreadable area')))),
          if (error != null)
            Text(
                tr('Nie udało się zapisać lub odczytać oznaczeń.',
                    'Could not load or save the marked areas.'),
                style: TextStyle(color: Theme.of(context).colorScheme.error)),
        ]);
  }
}
