import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show compute;
import 'package:flutter/material.dart';
import '../../database/local_record_owner.dart';
import '../../i18n/app_language.dart';
import 'pid_detail_photo.dart' show readPickedPid;
import 'pid_info.dart';
import 'pid_catalog.dart';
import 'pid_product_reference.dart';
import 'pid_mesh.dart';
import 'pid_part_preview.dart';
import 'pid_project.dart';
import 'pid_reader.dart';
import 'pid_schedule.dart';

/// All matches remain visible when the attached documents disagree.
class PidScheduleDetails extends StatelessWidget {
  const PidScheduleDetails(
      {super.key, required this.rows, required this.industry, this.preview = true});
  final List<PidScheduleRow> rows;
  final PidIndustry industry;
  final bool preview;
  @override
  Widget build(BuildContext context) {
    if (rows.isEmpty) return const SizedBox.shrink();
    String tr(String pl, String en) => context.tr(pl: pl, en: en);
    final pl = context.language == AppLanguage.pl;
    final style = Theme.of(context).textTheme;
    final r = rows.first;
    final (label, kind, valve) = r.family;
    final part = PipeTrace(
        0, 0, 64, 0, TraceInk.symbol, PidInfo(kind: kind ?? PidKind.drawingMark, valveType: valve));
    final example = switch (industry) {
      PidIndustry.general => ('KTM EB1', ktmBallExample),
      PidIndustry.pharmaceutical => ('Alfa Laval SBV', sanitaryBallExample),
      PidIndustry.refrigeration => ('HANTEMP SSBV', coldBallExample)
    };
    return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (rows.length > 1)
            Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Text(tr('Kilka pozycji ma to oznaczenie. Porównaj źródła.',
                    'Several entries share this tag. Compare their sources.'))),
          for (final entry in rows) ...[
            const Divider(),
            if (preview || !entry.isPipeLine)
              Text(pl ? entry.family.$1 : entry.type, style: style.titleMedium),
            if (pl && entry.family.$1 != entry.type && !entry.isPipeLine)
              Text(entry.type, style: style.bodySmall),
            if (entry.fields['description'] case final description?
                when description.toLowerCase() != entry.type.toLowerCase())
              Text(description),
            if (entry.fields['dn1'] case final d?)
              Text(
                  '${tr('Przyłącze 1', 'Port 1')} · ${entry.dn('dn1') == null ? d : 'DN ${entry.dn('dn1')}'}'),
            if (entry.fields['dn2'] case final d?)
              Text(
                  '${tr('Przyłącze 2', 'Port 2')} · ${entry.dn('dn2') == null ? d : 'DN ${entry.dn('dn2')}'}'),
            if (entry.fields['line'] case final id?) Text('${tr('Rurociąg', 'Pipe line')} · $id'),
            if (entry.isPipeLine) ...[
              if (entry.lineSizes.isNotEmpty)
                Text(
                    '${tr("Średnice na trasie", "Sizes on this line")} · ${entry.lineSizes.map((d) => 'DN $d').join(' / ')}'),
              if (entry.fields['lineSizes'] case final raw? when entry.lineSizes.isEmpty)
                Text('${tr("Średnice wg wykazu", "Sizes as listed")} · $raw'),
              if (entry.fields['lineDn'] case final main? when entry.uniformDn == null)
                Text(
                    '${tr("Średnica główna wg wykazu", "Main size as listed")} · ${entry.dn('lineDn') == null ? main : 'DN ${entry.dn('lineDn')}'}'),
              if (entry.lineSizes.length > 1)
                Text(tr('Średnica tego odcinka wymaga odrębnego oznaczenia.',
                    'A separate label is needed to identify the size of this segment.')),
              if (entry.fields['class'] case final cls?)
                Text('${tr("Klasa rurociągu", "Piping class")} · $cls'),
              if (entry.fields['fluid'] case final fluid?)
                Text('${tr("Kod medium", "Fluid code")} · $fluid'),
              if (entry.fields['from'] case final from?)
                Text('${tr("Początek wg wykazu", "From, per list")} · $from'),
              if (entry.fields['to'] case final to?)
                Text('${tr("Koniec wg wykazu", "To, per list")} · $to'),
            ],
            if (entry.fields['material'] case final material?)
              Text('${tr('Materiał', 'Material')} · $material'),
            const SizedBox(height: 5),
            Text(
                [
                  entry.file,
                  if (entry.sheet.isNotEmpty) entry.sheet,
                  '${entry.tab} · ${tr('wiersz', 'row')} ${entry.row}'
                ].join(' · '),
                style: style.bodySmall),
          ],
          if (rows.length == 1 && preview && kind != null && !r.isPipeLine) ...[
            const SizedBox(height: 10),
            Text(tr('Przykładowy kształt części', 'Representative part shape'),
                style: style.labelMedium),
            const SizedBox(height: 4),
            PidPartPreview(
                mesh: PipeMesh([part], referenceRadius: 5, industry: industry),
                title: pl ? label : r.type,
                yaw: -.48,
                pitch: .42,
                scale: .86,
                height: 155),
            if (valve == ValveType.ball)
              TextButton.icon(
                  onPressed: () =>
                      openPidProductReference(context, example.$2, pl),
                  icon: const Icon(Icons.open_in_new, size: 15),
                  label: Text(tr('Przykład · ${example.$1}', 'Example · ${example.$1}'))),
          ]
        ]);
  }
}

class PidSchedulePanel extends StatefulWidget {
  const PidSchedulePanel(
      {super.key,
      required this.project,
      required this.owner,
      required this.rows,
      required this.onSaved,
      required this.onOpen,
      required this.tags,
      required this.modelTags});
  final PidProject project;
  final LocalRecordOwner owner;
  final List<PidScheduleRow> rows;
  final Set<String> tags, modelTags;
  final Future<void> Function() onSaved;
  final ValueChanged<String> onOpen;
  @override
  State<PidSchedulePanel> createState() => _PidSchedulePanelState();
}

class _PidSchedulePanelState extends State<PidSchedulePanel> {
  bool busy = false;
  String query = '';
  int shown = 12;
  String tr(String pl, String en) => context.tr(pl: pl, en: en);
  Future<void> attach() async {
    if (busy) return;
    final project = widget.project, owner = widget.owner;
    setState(() => busy = true);
    try {
      final file = (await FilePicker.platform.pickFiles(
              dialogTitle: tr('Wybierz wykaz części', 'Choose an equipment, valve or line list'),
              type: FileType.custom,
              allowedExtensions: ['xlsx', 'xlsm'],
              withReadStream: true))
          ?.files
          .single;
      if (!mounted || file == null) return;
      final items = await compute(readPidSchedule, (await readPickedPid(file), file.name));
      if (!mounted) return;
      owner.requireCurrent();
      final options = items.map((r) => r.sheet).toSet().toList()..sort();
      String? scope = pidScheduleScope(project.name, options);
      if (scope == null && options.length == 1) scope = options.single;
      final chosen = await showDialog<String>(
          context: context,
          builder: (ctx) => StatefulBuilder(builder: (ctx, refresh) {
                final matching = items.where((r) => r.sheet == scope).toList();
                final keys = matching.map((r) => PidScheduleRow.key(r.tag)).toSet();
                final count = keys.intersection(widget.tags).length;
                return AlertDialog(
                    scrollable: true,
                    title: Text(tr('Powiąż wykaz z rysunkiem', 'Link the list to the drawing')),
                    content: SizedBox(
                        width: 390,
                        child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(file.name, style: Theme.of(ctx).textTheme.titleSmall),
                              Text(project.name),
                              const SizedBox(height: 12),
                              DropdownButtonFormField<String>(
                                  initialValue: scope,
                                  isExpanded: true,
                                  decoration: InputDecoration(
                                      labelText: tr(
                                          'Numer rysunku w wykazie', 'Drawing number in the list')),
                                  items: [
                                    for (final option in options)
                                      DropdownMenuItem(
                                          value: option,
                                          child: Text(
                                              option.isEmpty
                                                  ? tr('Bez numeru rysunku', 'Unspecified drawing')
                                                  : option,
                                              overflow: TextOverflow.ellipsis))
                                  ],
                                  onChanged: (s) => refresh(() => scope = s)),
                              const SizedBox(height: 12),
                              if (scope != null)
                                Text(tr(
                                    'Pozycje w wykazie: ${matching.length}. Oznaczenia znalezione również na rysunku: $count.',
                                    'List entries: ${matching.length}. Tags also found on the drawing: $count.'))
                              else
                                Text(tr('Wybierz rysunek, którego dotyczy ten projekt.',
                                    'Choose the drawing for this project.')),
                              if (matching.any((r) => r.isPipeLine))
                                Text(tr(
                                    'Jedna średnica w wykazie może uzupełnić powiązane odcinki. Przy kilku średnicach zobaczysz ich listę.',
                                    'A single listed size can identify linked segments. When several sizes are listed, all options are shown.'))
                              else if (scope != null && widget.project.origin == 'pdfText')
                                Text(tr(
                                    'Model uwzględni dopasowane symbole zaworów i przyległe odcinki odczytane z PDF.',
                                    'The model will include matched valve symbols and adjoining pipe segments read from the PDF.')),
                              if (widget.rows
                                  .any((r) => r.file.toLowerCase() == file.name.toLowerCase()))
                                Text(tr(
                                    'Ten plik jest już dołączony. Zapis zaktualizuje jego pozycje.',
                                    'This file is already linked. Saving updates its entries.')),
                            ])),
                    actions: [
                      TextButton(
                          onPressed: () => Navigator.pop(ctx), child: Text(tr('Anuluj', 'Cancel'))),
                      FilledButton(
                          onPressed: scope == null ? null : () => Navigator.pop(ctx, scope),
                          child: Text(tr('Dołącz wykaz', 'Attach list')))
                    ]);
              }));
      if (chosen == null || !mounted || widget.project.id != project.id) return;
      await PidStore.saveSchedule(
          project.id, items.where((r) => r.sheet == chosen).toList(), owner);
      if (mounted && widget.project.id == project.id) await widget.onSaved();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(e is FormatException && e.message == 'columns'
                ? tr(
                    'Wykaz części wymaga oznaczenia i typu. Wykaz rurociągów wymaga oznaczenia, średnicy, początku i końca.',
                    'Parts lists need tag and type. Line lists need tag, size, start and end.')
                : tr('Nie udało się odczytać wykazu. Wybierz plik XLSX lub XLSM do 16 MB.',
                    'Could not read the list. Choose an XLSX or XLSM file up to 16 MB.'))));
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final attachButton = TextButton.icon(
        onPressed: busy ? null : attach,
        icon: const Icon(Icons.table_chart_outlined),
        label: Text(tr('Dołącz wykaz części', 'Attach a parts list')));
    if (widget.rows.isEmpty) return Align(alignment: Alignment.centerLeft, child: attachButton);
    final index = indexPidSchedule(widget.rows);
    final keys = index.keys.where((tag) => tag.contains(query.trim().toUpperCase())).toList()
      ..sort();
    final named = index.keys.toSet();
    final modeled = named.intersection(widget.modelTags).length;
    final located = named.intersection(widget.tags).length;
    final counts = [
      tr('W modelu 3D · $modeled', 'In the 3D model · $modeled'),
      if (located > modeled)
        tr('Tylko na arkuszu · ${located - modeled}', 'On sheet only · ${located - modeled}'),
      if (named.length > located)
        tr('Bez położenia · ${named.length - located}', 'Unlocated · ${named.length - located}'),
    ];
    return ExpansionTile(
        leading: const Icon(Icons.table_chart_outlined),
        title: Text(tr('Wykaz części', 'Parts list')),
        subtitle: Text(counts.join('   ')),
        children: [
          Align(alignment: Alignment.centerLeft, child: attachButton),
          Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: TextField(
                  decoration: InputDecoration(
                      labelText: tr('Znajdź oznaczenie w wykazie', 'Find a tag in the list'),
                      prefixIcon: const Icon(Icons.search)),
                  onChanged: (s) => setState(() {
                        query = s;
                        shown = 12;
                      }))),
          for (final tag in keys.take(shown))
            ListTile(
                title: Text(tag),
                subtitle: Text(index[tag]!.length == 1
                    ? (context.language == AppLanguage.pl
                        ? index[tag]!.first.family.$1
                        : index[tag]!.first.type)
                    : tr('Kilka pozycji', 'Multiple entries')),
                trailing: Tooltip(
                    message: widget.modelTags.contains(tag)
                        ? tr('W modelu 3D', 'In the 3D model')
                        : widget.tags.contains(tag)
                            ? tr('Opis na arkuszu', 'Label on the sheet')
                            : tr('Brak położenia', 'No location'),
                    child: Icon(widget.modelTags.contains(tag)
                        ? Icons.view_in_ar_outlined
                        : widget.tags.contains(tag)
                            ? Icons.my_location
                            : Icons.article_outlined)),
                onTap: () => widget.onOpen(tag)),
          if (keys.isEmpty)
            Padding(
                padding: const EdgeInsets.all(12),
                child:
                    Text(tr('Brak takiego oznaczenia w wykazie.', 'No matching tag in the list.'))),
          if (keys.length > shown)
            TextButton(
                onPressed: () => setState(() => shown += 25),
                child: Text(tr('Pokaż kolejne', 'Show more'))),
        ]);
  }
}
