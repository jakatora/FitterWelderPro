import 'package:flutter/material.dart';
import '../../i18n/app_language.dart';
import '../../utils/decimal_parse.dart';
import 'pid_info.dart';
import 'pid_project.dart' show PidValveMarkings;

class PidEditor extends StatefulWidget {
  const PidEditor(this.info, {super.key,this.sourcePreview,this.readMarkings});
  final Future<PidValveMarkings> Function()? readMarkings;
  final Widget? sourcePreview;
  final PidInfo info;
  @override
  State<PidEditor> createState() => _PidEditorState();
}

class _PidEditorState extends State<PidEditor> {
  late var kind = widget.info.kind;
  late var valveType = widget.info.valveType;
  late var drive = widget.info.drive;
  late final fields = [
    widget.info.tag,
    widget.info.route,
    widget.info.dn,
    widget.info.from,
    widget.info.to,
    widget.info.original,
    widget.info.outerDiameterMm?.toString() ?? '',
    widget.info.wallMm?.toString() ?? ''
  ].map((s) => TextEditingController(text: s)).toList();
  late final article = TextEditingController(text: widget.info.article);
  final form = GlobalKey<FormState>();
  bool reading=false;
  PidValveMarkings? suggestions;
  Future<void> readMarkings() async {
    if(reading || widget.readMarkings==null)return;
    setState(()=>reading=true);
    try {
      final result=await widget.readMarkings!();
      if(mounted)setState(()=>suggestions=result);
    } catch (_) {
      if(mounted)setState(()=>suggestions=(tag:null,number:null));
    } finally {
      if(mounted)setState(()=>reading=false);
    }
  }

  @override
  void dispose() {
    for (final c in fields) {
      c.dispose();
    }
    article.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final pl = context.language == AppLanguage.pl;
    String tr(String p, String e) => pl ? p : e;
    final labels = pl
        ? [
            'Oznaczenie elementu',
            'Oznaczenie trasy',
            'Średnica nominalna DN',
            'Pierwsze połączenie',
            'Drugie połączenie',
            'Opis z rysunku',
            'Średnica zewnętrzna [mm]',
            'Grubość ścianki [mm]'
          ]
        : [
            'Element tag',
            'Route tag',
            'Nominal diameter DN',
            'First connection',
            'Second connection',
            'Drawing description',
            'Outside diameter [mm]',
            'Wall thickness [mm]'
          ];
    InputDecoration decoration(String name) => InputDecoration(
      labelText: name,
      floatingLabelBehavior: FloatingLabelBehavior.always,
      errorMaxLines: 5,
      counterText: '',
    );
    return AlertDialog(
        insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
        title: Text(tr('Dane elementu', 'Element details')),
        content: SizedBox(
            width: 390,
            child: SingleChildScrollView(
                child: Form(
                    key: form,
                    child: Column(mainAxisSize: MainAxisSize.min, children: [
                      if(widget.sourcePreview case final preview?) ...[
                        preview,
                        if(widget.readMarkings!=null && (widget.info.tag.isEmpty || widget.info.dn.isEmpty))
                          if(reading) const Padding(padding:EdgeInsets.all(12),child:LinearProgressIndicator())
                          else if(suggestions case final result?)
                            Padding(padding:const EdgeInsets.only(top:8),child:Wrap(spacing:6,runSpacing:6,children:[
                              if(result.tag case final value? when widget.info.tag.isEmpty)
                                ActionChip(label:Text(tr('Wpisz oznaczenie $value','Use tag $value')),
                                    onPressed:()=>setState(()=>fields[0].text=value)),
                              if(result.number case final value? when widget.info.dn.isEmpty)
                                ActionChip(label:Text(tr('Użyj $value jako DN','Use $value as DN')),
                                    onPressed:()=>setState(()=>fields[2].text=value)),
                              if((result.tag==null || widget.info.tag.isNotEmpty) &&
                                  (result.number==null || widget.info.dn.isNotEmpty))
                                Text(tr('Brak zgodnego odczytu. Możesz przepisać napis ze zdjęcia.',
                                    'No consistent reading. You can enter the markings from the photo.'),
                                    style:Theme.of(context).textTheme.bodySmall),
                            ]))
                          else TextButton.icon(onPressed:readMarkings,icon:const Icon(Icons.text_fields),
                              label:Text(tr('Odczytaj oznaczenia ze zdjęcia','Read markings from photo'))),
                        const SizedBox(height:12)
                      ],
                      DropdownButtonFormField<PidKind>(
                          isExpanded: true,
                          initialValue: kind,
                          decoration: InputDecoration(labelText: tr('Element', 'Element')),
                          items: [
                            for (final k in PidKind.values)
                              DropdownMenuItem(value: k, child: Text(PidInfo(kind: k).noun(pl)))
                          ],
                          onChanged: (v) => setState(() => kind = v!)),
                      if (kind == PidKind.valve)
                        DropdownButtonFormField<ValveType>(
                            isExpanded: true,
                            initialValue: valveType,
                            decoration: InputDecoration(labelText: tr('Typ zaworu', 'Valve type')),
                            items: [
                              for (final v in ValveType.values)
                                DropdownMenuItem(
                                    value: v,
                                    child: Text(v == ValveType.unknown
                                        ? tr('Do ustalenia', 'Unknown')
                                        : PidInfo(kind: PidKind.valve, valveType: v).noun(pl)))
                            ],
                            onChanged: (v) => setState(() => valveType = v!)),
                      if (kind == PidKind.valve)
                        DropdownButtonFormField<ValveDrive>(
                            isExpanded: true,
                            initialValue: drive,
                            decoration: InputDecoration(labelText: tr('Napęd', 'Actuation')),
                            items: [
                              for (final v in ValveDrive.values)
                                DropdownMenuItem(
                                    value: v,
                                    child: Text((pl
                                        ? ['Do ustalenia', 'Dźwignia', 'Pokrętło', 'Siłownik']
                                        : ['Unknown', 'Lever', 'Handwheel', 'Actuator'])[v.index]))
                            ],
                            onChanged: (v) => setState(() => drive = v!)),
                      if (kind != PidKind.pipe && kind != PidKind.drawingMark)
                        Padding(
                          padding: const EdgeInsets.only(top: 10),
                          child: TextFormField(
                            controller: article,
                            maxLength: 80,
                            decoration: decoration(tr('Numer katalogowy', 'Part number')))),
                      for (var i = 0; i < (kind == PidKind.pipe ? fields.length : 6); i++)
                        Padding(
                            padding: const EdgeInsets.only(top: 10),
                            child: TextFormField(
                                controller: fields[i],
                                maxLength: 96,
                                decoration: decoration(labels[i]),
                                validator: (v) {
                                  if (i >= 6 && (v ?? '').trim().isNotEmpty) {
                                    final n = parseDecimal(v);
                                    if (n == null || !n.isFinite || n <= 0) {
                                      return tr('Podaj dodatnią wartość w mm.',
                                          'Enter a positive value in mm.');
                                    }
                                    final od =
                                        parseDecimal(fields[6].text);
                                    if (i == 7 && od != null && 2 * n >= od) {
                                      return tr('Dwie ścianki muszą być cieńsze od średnicy.',
                                          'Two walls must fit inside the diameter.');
                                    }
                                  }
                                  return i == 2 &&
                                          v != null &&
                                          v.isNotEmpty &&
                                          !RegExp(r'^[1-9]\d{0,3}$').hasMatch(v.trim())
                                      ? tr('Wpisz rozmiar DN, np. 50.', 'Enter a DN size, e.g. 50.')
                                      : null;
                                })),
                    ])))),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: Text(tr('Anuluj', 'Cancel'))),
          FilledButton(
              onPressed: () {
                final invalid = form.currentState!.validateGranularly();
                if (invalid.isNotEmpty) {
                  final field = invalid.first;
                  FocusScope.of(context).unfocus();
                  WidgetsBinding.instance.addPostFrameCallback((_) {
                    if (!field.mounted || !field.hasError) return;
                    Scrollable.ensureVisible(field.context, alignment: .4,
                        duration: const Duration(milliseconds: 220));
                  });
                  return;
                }
                final s = fields.map((c) => c.text.trim()).toList();
                final samePart = kind == widget.info.kind && s[0] == widget.info.tag;
                final sameReference = samePart &&
                    kind == PidKind.pipe &&
                    s[1] == widget.info.route &&
                    s[2] == widget.info.dn &&
                    s[5] == widget.info.original;
                double? dimension(int index) =>
                    kind == PidKind.pipe ? parseDecimal(s[index]) : null;
                final od = dimension(6), wall = dimension(7);
                Navigator.pop(
                    context,
                    PidInfo(
                        kind: kind,
                        vectorKey: widget.info.vectorKey,
                        controlMark: kind == PidKind.drawingMark && widget.info.controlMark,
                        mirrored: widget.info.mirrored,
                        tag: s[0],
                        article: kind == PidKind.pipe || kind == PidKind.drawingMark
                            ? ''
                            : article.text.trim(),
                        route: s[1],
                        localRoute: s[1]==widget.info.route && widget.info.localRoute,
                        routeConflict: kind == PidKind.pipe &&
                            s[0].isEmpty &&
                            s[1].isEmpty &&
                            widget.info.routeConflict,
                        dn: s[2],
                        dnOrigin: s[2] == widget.info.dn &&
                                (widget.info.dnOrigin != 'dexpi' ||
                                    (kind == PidKind.pipe ? sameReference : samePart))
                            ? widget.info.dnOrigin
                            : 'manual',
                        drawingReference: samePart ? widget.info.drawingReference : null,
                        equipmentReference: samePart ? widget.info.equipmentReference : null,
                        flowMark: kind==PidKind.pipe?widget.info.flowMark:null,
                        evrbTags:kind==PidKind.evrb?widget.info.evrbTags:const [],
                        pipeReference: sameReference ? widget.info.pipeReference : null,
                        userFluid: sameReference ? widget.info.userFluid : '',
                        odConflict: kind == PidKind.pipe && s[6].isEmpty && widget.info.odConflict,
                        wallConflict:
                            kind == PidKind.pipe && s[7].isEmpty && widget.info.wallConflict,
                        outerDiameterMm: od,
                        wallMm: wall,
                        odOrigin:
                            od == widget.info.outerDiameterMm ? widget.info.odOrigin : 'manual',
                        wallOrigin: wall == widget.info.wallMm ? widget.info.wallOrigin : 'manual',
                        from: s[3],
                        to: s[4],
                        original: s[5],
                        legendCaption: kind == PidKind.valve &&
                                valveType == widget.info.valveType
                            ? widget.info.legendCaption
                            : '',
                        valveType: kind == PidKind.valve ? valveType : ValveType.unknown,
                        drive: kind == PidKind.valve ? drive : ValveDrive.unknown,
                        source: PidSource.edited,
                        evidence: widget.info.evidence));
              },
              child: Text(tr('Zapisz', 'Save')))
        ]);
  }
}
