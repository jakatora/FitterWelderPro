import '../../widgets/workshop_app_bar.dart';
import 'package:flutter/material.dart';
import '../../i18n/app_language.dart';
import 'pid_focus_scan.dart';
import 'pid_additions_map.dart';
import 'pid_info.dart';
import 'pid_location.dart';
import 'pid_project.dart';
import 'pid_reader.dart';

class PidFocusView extends StatefulWidget {
  const PidFocusView(
      {super.key,
      required this.drawing,
      required this.region,
      required this.parts,
      required this.notes,
      required this.thumbnail});
  final PidDrawing drawing;
  final Rect region;
  final List<PipeTrace> parts;
  final List<PidNote> notes;
  final Widget Function(Rect, double, double) thumbnail;
  @override
  State<PidFocusView> createState() => _PidFocusViewState();
}

typedef _Candidate = ({PipeTrace part, PipeTrace? existing});

class _PidFocusViewState extends State<PidFocusView> {
  late final Future<List<_Candidate>> matches = find();
  final checked = <PipeTrace>{};
  String tr(String p, String e) => context.tr(pl: p, en: e);
  bool get fullSheet => widget.region == const Rect.fromLTWH(0,0,1,1);
  Future<List<_Candidate>> find() async {
    if(fullSheet) {
      final fresh=await readPidSheetAdditions(widget.drawing,widget.notes,widget.parts);
      fresh.sort((a,b) {
        if((a.info.kind==PidKind.pipe)!=(b.info.kind==PidKind.pipe))return a.info.kind==PidKind.pipe?1:-1;
        final y=pidFocusBounds(a).center.dy.compareTo(pidFocusBounds(b).center.dy);
        return y!=0?y:a.x1.compareTo(b.x1);
      });
      return [for(final t in fresh)(part:t,existing:null)];
    }

    final found =
        await readFocusedPidArea(widget.drawing, widget.region, widget.notes);
    final kept = <PipeTrace>[], rows = <_Candidate>[];
    for (final t in found) {
      if (existingForFocusedPart(t, kept) != null) continue;
      kept.add(t);
      rows.add((part: t, existing: existingForFocusedPart(t, widget.parts)));
    }
    return rows
      ..sort((a, b) {
        if ((a.existing == null) != (b.existing == null)) {
          return a.existing == null ? -1 : 1;
        }
        final y = a.part.info.evidence!.center.dy
            .compareTo(b.part.info.evidence!.center.dy);
        return y != 0 ? y : a.part.x1.compareTo(b.part.x1);
      });
  }

  String name(PipeTrace t) {
    final pl = context.language == AppLanguage.pl;
    if (t.info.kind == PidKind.valve &&
        t.info.valveType == ValveType.unknown &&
        t.info.tag.isEmpty) {
      return tr('Symbol zaworu', 'Valve symbol');
    }
    return t.info.label(pl);
  }

  Widget candidate(_Candidate row, int index) {
    final t = row.part, box = pidFocusBounds(t), matched = row.existing;
    void toggle() => setState(() {
          if (!checked.remove(t)) checked.add(t);
        });
    return ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 3),
        leading: widget.thumbnail(box, 58, 48),
        title: Text(name(matched ?? t)),
        subtitle: Text(matched != null
            ? tr('Już w modelu', 'Already in model')
            : tr('Do sprawdzenia', 'To verify')),
        onTap: matched == null ? toggle : () => locate(t),
        trailing: Row(mainAxisSize: MainAxisSize.min, children: [
          IconButton(
              key: ValueKey('focus-locate-$index'),
              tooltip:
                  tr('Pokaż miejsce na całym arkuszu', 'Locate on full sheet'),
              icon: const Icon(Icons.my_location),
              onPressed: () => locate(t)),
          if (matched == null)
            Checkbox(value: checked.contains(t), onChanged: (_) => toggle())
        ]));
  }

  Future<void> locate(PipeTrace t) => showDialog<void>(
      context: context,
      builder: (_) => PidPartLocation(
          drawing: widget.drawing, region: pidFocusBounds(t), title: name(t)));
  @override
  Widget build(BuildContext context) {
    final full = Rect.fromLTRB(
        widget.region.left * widget.drawing.width,
        widget.region.top * widget.drawing.height,
        widget.region.right * widget.drawing.width,
        widget.region.bottom * widget.drawing.height);
    return Dialog.fullscreen(
        child: Scaffold(
            appBar: workshopAppBar(context,
                leading: const CloseButton(),
                title: Text(fullSheet ? tr('Uzupełnij model','Complete the model') : tr('Części we fragmencie', 'Parts in selection'))),
            body: SafeArea(
                child: Center(
                    child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 760),
                        child: FutureBuilder<List<_Candidate>>(
                            future: matches,
                            builder: (context, state) {
                              final rows = state.data;
                              final addable = rows
                                      ?.where((r) => r.existing == null)
                                      .length ??
                                  0;
                              final pipes = [for(final row in rows??const <_Candidate>[]) if(row.part.info.kind==PidKind.pipe)row.part];
                              final allPipes=pipes.isNotEmpty && pipes.every(checked.contains);
                              return Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    Padding(
                                        padding: const EdgeInsets.fromLTRB(
                                            16, 8, 16, 8),
                                        child: widget.thumbnail(
                                            full,
                                            600,
                                            MediaQuery.sizeOf(context).height <
                                                    550
                                                ? 70
                                                : 105)),
                                    const Divider(height: 1),
                                    if (state.hasError)
                                      Expanded(
                                          child: Center(
                                              child: Padding(
                                                  padding:
                                                      const EdgeInsets.all(16),
                                                  child: Text(state.error
                                                          is FormatException
                                                      ? tr(
                                                          'Zaznacz większy fragment arkusza.',
                                                          'Select a larger area of the sheet.')
                                                      : tr(
                                                          'Nie udało się odczytać fragmentu.',
                                                          'The selected area could not be read.')))))
                                    else if (rows == null)
                                      Expanded(
                                          child: Center(
                                              child: Column(
                                                  mainAxisSize:
                                                      MainAxisSize.min,
                                                  children: [
                                            const CircularProgressIndicator(),
                                            const SizedBox(height: 14),
                                            Text(tr(
                                                'Odczytywanie części ze zdjęcia…',
                                                'Reading parts from the image…'))
                                          ])))
                                    else if (rows.isEmpty)
                                      Expanded(
                                          child: Center(
                                              child: Padding(
                                                  padding:
                                                      const EdgeInsets.all(16),
                                                  child: Text(fullSheet ? tr('Ponowny odczyt nie znalazł dodatkowych rur ani części.','The new reading found no additional pipes or parts.') : tr(
                                                      'Brak wyraźnych symboli w zaznaczeniu. Spróbuj objąć cały symbol z krótkim odcinkiem rury.',
                                                      'No clear symbols in this area. Include the whole symbol and a short length of pipe.')))))
                                    else ...[
                                      Padding(
                                          padding: const EdgeInsets.fromLTRB(
                                              16, 12, 16, 6),
                                          child: Text(fullSheet ? tr('Nowe propozycje · rury ${pipes.length}, części ${rows.length-pipes.length}. Sprawdź je na zdjęciu.',
                                                  'New suggestions · pipes ${pipes.length}, parts ${rows.length-pipes.length}. Check them on the photo.') : addable > 0
                                              ? tr(
                                                  'Zaznacz części do dodania na pełnym arkuszu.',
                                                  'Select parts to add to the full sheet.')
                                              : tr(
                                                  'Wszystkie znalezione części są już w modelu.',
                                                  'All detected parts are already in the model.'))),
                                      if(fullSheet) Padding(padding:const EdgeInsets.symmetric(horizontal:12),child:Wrap(spacing:10,children:[
                                        OutlinedButton.icon(key:const ValueKey('review-proposals-map'),icon:const Icon(Icons.map_outlined),
                                          label:Text(tr('Sprawdź na rysunku','Check on drawing')),onPressed:() async {
                                            final choice=await showDialog<Set<PipeTrace>>(context:context,builder:(_)=>PidAdditionsMap(
                                                drawing:widget.drawing,parts:[for(final r in rows)r.part],selected:checked));
                                            if(choice!=null && mounted)setState((){checked.clear();checked.addAll(choice);});
                                          }),
                                        if(pipes.isNotEmpty) TextButton.icon(
                                          key:const ValueKey('focus-select-pipes'),
                                          onPressed:()=>setState((){
                                            if(allPipes){checked.removeAll(pipes);}else{checked.addAll(pipes);}
                                          }),
                                          icon:Icon(allPipes?Icons.check_box:Icons.check_box_outline_blank),
                                          label:Text(allPipes?tr('Odznacz odcinki rur','Deselect pipe sections'):tr('Zaznacz odcinki rur','Select pipe sections'))),
                                      ])),
                                      Expanded(
                                          child: ListView.separated(
                                              itemCount: rows.length,
                                              separatorBuilder: (_, index) =>
                                                  const Divider(height: 1),
                                              itemBuilder: (_, i) =>
                                                  candidate(rows[i], i))),
                                      if (addable > 0)
                                        Padding(
                                            padding: const EdgeInsets.all(12),
                                            child: FilledButton.icon(
                                                onPressed: checked.isEmpty
                                                    ? null
                                                    : () => Navigator.pop(
                                                        context,
                                                        checked.toList()),
                                                icon: const Icon(Icons.add),
                                                label: Text(checked.isEmpty
                                                    ? tr('Dodaj do modelu',
                                                        'Add to model')
                                                    : tr(
                                                        'Dodaj do modelu (${checked.length})',
                                                        'Add to model (${checked.length})')))),
                                    ]
                                  ]);
                            }))))));
  }
}
