// Szablony cięcia 1:1 — owijki na rurę. Trzy tryby warsztatowe:
// cięcie skośne, siodło rura w rurę i kolano segmentowe.
// Matematyka: wrap_around_template_math.dart (czysty Dart).
// PDF 1:1 z kafelkowaniem A4/A3: wrap_around_template_pdf.dart.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:pdf/widgets.dart' as pw;

import '../../data/pipe_schedules.dart';
import '../../domain/quotes/quote_calculator.dart' show formatQty;
import '../../i18n/app_language.dart';
import '../../services/save_or_share_pdf.dart';
import '../../theme/app_theme.dart';
import '../../utils/haptic.dart';
import '../../widgets/number_field.dart';
import '../../widgets/readout.dart';
import '../../widgets/workshop_app_bar.dart';
import '../../widgets/workspace_body.dart';
import '../quotes/quote_widgets.dart';
import 'wrap_around_preview.dart';
import 'wrap_around_template_math.dart';
import 'wrap_around_template_pdf.dart';

typedef WrapSharePdf = Future<bool> Function(
  Uint8List bytes,
  String fileName,
  bool english,
  bool Function() canDeliver,
);

Future<bool> _defaultSharePdf(
  Uint8List bytes,
  String fileName,
  bool english,
  bool Function() canDeliver,
) async {
  final outcome = await saveOrSharePdf(
    bytes,
    fileName: fileName,
    english: english,
    subject: english ? '1:1 pipe wrap template' : 'Szablon owijki 1:1',
    canDeliver: canDeliver,
  );
  return outcome.completed;
}

class WrapTemplatesPage extends StatefulWidget {
  const WrapTemplatesPage({super.key, this.sharePdf});

  final WrapSharePdf? sharePdf;

  @override
  State<WrapTemplatesPage> createState() => _WrapTemplatesPageState();
}

class _WrapTemplatesPageState extends State<WrapTemplatesPage> {
  WrapMode _mode = WrapMode.miter;
  WrapPaper _paper = WrapPaper.a4;
  WrapCutDiameter _cutDiameter = WrapCutDiameter.outside;
  int? _dn = 50;
  int _divisions = 16;
  bool _stepMode = false;
  int _welds = 3;
  bool _exporting = false;
  int _revision = 0;

  final _od = TextEditingController(text: '60,3');
  final _wall = TextEditingController(text: '3,91');
  final _id = TextEditingController();
  final _angle = TextEditingController(text: '45');
  final _step = TextEditingController(text: '20');
  final _margin = TextEditingController(text: '0');
  final _header = TextEditingController(text: '114,3');
  final _saddleAngle = TextEditingController(text: '90');
  final _offset = TextEditingController(text: '0');
  final _bendAngle = TextEditingController(text: '90');
  final _radius = TextEditingController(text: '90,45');

  @override
  void dispose() {
    for (final c in [
      _od,
      _wall,
      _id,
      _angle,
      _step,
      _margin,
      _header,
      _saddleAngle,
      _offset,
      _bendAngle,
      _radius,
    ]) {
      c.dispose();
    }
    super.dispose();
  }

  void _edit(VoidCallback change) {
    setState(() {
      _revision++;
      change();
    });
  }

  String _mm(double value, {int d = 1}) {
    final formatted = formatQty(value, decimals: d);
    return context.language == AppLanguage.en
        ? formatted.replaceAll(',', '.')
        : formatted;
  }

  WrapTemplateInput get _input => WrapTemplateInput(
        mode: _mode,
        odMm: parseDecimal(_od.text) ?? double.nan,
        wallMm: parseDecimal(_wall.text) ?? 0,
        idMm: parseDecimal(_id.text) ?? 0,
        cutAngleDeg: parseDecimal(_angle.text) ?? double.nan,
        divisions: _stepMode ? 0 : _divisions,
        stepMm: _stepMode ? (parseDecimal(_step.text) ?? double.nan) : 0,
        marginMm: parseDecimal(_margin.text) ?? 0,
        headerOdMm: parseDecimal(_header.text) ?? double.nan,
        saddleAngleDeg: parseDecimal(_saddleAngle.text) ?? double.nan,
        offsetMm: parseDecimal(_offset.text) ?? 0,
        cutDiameter: _cutDiameter,
        bendAngleDeg: parseDecimal(_bendAngle.text) ?? double.nan,
        welds: _welds,
        radiusMm: parseDecimal(_radius.text) ?? double.nan,
      );

  void _pickDn(int? dn) {
    final row = pipeRowForDn(dn ?? -1);
    _edit(() {
      _dn = dn;
      if (row != null) {
        _od.text = numText(row.od);
        final wall = row.walls['40'] ?? row.walls['STD'];
        if (wall != null) _wall.text = numText(wall);
        if (_mode == WrapMode.segmentedBend) {
          _radius.text = numText(1.5 * row.od);
        }
      }
    });
  }

  String _issueText(WrapIssue issue) => switch (issue) {
        WrapIssue.od => context.tr(
            pl: 'Podaj średnicę zewnętrzną OD od 6 do 2000 mm.',
            en: 'Enter an outside diameter OD from 6 to 2000 mm.'),
        WrapIssue.headerOd => context.tr(
            pl: 'Podaj OD kolektora od 6 do 2000 mm.',
            en: 'Enter a header OD from 6 to 2000 mm.'),
        WrapIssue.branchOd => context.tr(
            pl: 'Średnica cięcia gałęzi jest za mała.',
            en: 'The branch cut diameter is too small.'),
        WrapIssue.branchExceedsHeader => context.tr(
            pl: 'Gałąź nie może być większa od kolektora.',
            en: 'The branch cannot be larger than the header.'),
        WrapIssue.wall => context.tr(
            pl: 'Podaj grubość ścianki mniejszą od połowy OD (albo ID).',
            en: 'Enter a wall thinner than half the OD (or enter the ID).'),
        WrapIssue.cutAngle => context.tr(
            pl: 'Kąt cięcia skośnego: od 5° do 60° od prostopadłej.',
            en: 'Miter cut angle: 5° to 60° from square.'),
        WrapIssue.saddleAngle => context.tr(
            pl: 'Kąt wpięcia: od 30° do 90°.',
            en: 'Branch angle: 30° to 90°.'),
        WrapIssue.bendAngle => context.tr(
            pl: 'Kąt kolana: powyżej 0° i do 180°.',
            en: 'Bend angle: above 0° and up to 180°.'),
        WrapIssue.welds => context.tr(
            pl: 'Liczba spoin kolana: od 2 do 8.',
            en: 'Bend weld count: 2 to 8.'),
        WrapIssue.radius => context.tr(
            pl: 'Podaj promień gięcia R.', en: 'Enter the bend radius R.'),
        WrapIssue.radiusTooSmall => context.tr(
            pl: 'Promień musi być większy niż połowa OD.',
            en: 'The radius must exceed half the OD.'),
        WrapIssue.offset => context.tr(
            pl: 'Przesunięcie osiowe jest poza zakresem.',
            en: 'The axial offset is out of range.'),
        WrapIssue.offsetMissesHeader => context.tr(
            pl: 'Przy tym przesunięciu gałąź schodzi z kolektora.',
            en: 'With this offset the branch leaves the header.'),
        WrapIssue.divisions => context.tr(
            pl: 'Liczba podziałów: od 4 do 72.',
            en: 'Division count: 4 to 72.'),
        WrapIssue.step => context.tr(
            pl: 'Krok po obwodzie musi być dodatni i nie większy niż 1/4 obwodu.',
            en: 'The circumference step must be positive and at most 1/4 of the wrap.'),
        WrapIssue.margin => context.tr(
            pl: 'Naddatek: od 0 do 200 mm.',
            en: 'Allowance: 0 to 200 mm.'),
        WrapIssue.insideDiameter => context.tr(
            pl: 'Średnica wewnętrzna musi być mniejsza od OD.',
            en: 'The inside diameter must be smaller than the OD.'),
        WrapIssue.nonFinite => context.tr(
            pl: 'Wpisz liczby — bez tekstu i bez pustych pól wymaganych.',
            en: 'Enter numbers — no text and no empty required fields.'),
      };

  Future<void> _export(WrapTemplate template) async {
    if (_exporting || !template.isValid) return;
    setState(() => _exporting = true);
    final revision = _revision;
    final language = AppLanguageScope.of(context);
    final en = language.value == AppLanguage.en;
    bool current() =>
        mounted &&
        revision == _revision &&
        (language.value == AppLanguage.en) == en;
    try {
      final font =
          pw.Font.ttf(await rootBundle.load('assets/fonts/Roboto-Regular.ttf'));
      final bold =
          pw.Font.ttf(await rootBundle.load('assets/fonts/Roboto-Bold.ttf'));
      final bytes = await buildWrapAroundPdf(
        template,
        font: font,
        bold: bold,
        en: en,
        generatedAt: DateTime.now(),
        paper: _paper,
        dn: _dn,
      );
      if (!current()) return;
      final share = widget.sharePdf ?? _defaultSharePdf;
      final name = en
          ? 'wrap_1to1_${template.input.mode.name}_${template.wrapOdMm.toStringAsFixed(1)}.pdf'
          : 'owijka_1do1_${template.input.mode.name}_${template.wrapOdMm.toStringAsFixed(1)}.pdf';
      final ok = await share(bytes, name, en, current);
      if (current() && ok) await Haptic.saved();
    } catch (_) {
      if (!mounted || !current()) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(context.tr(
              pl: 'Nie udało się przygotować PDF.',
              en: 'Could not prepare the PDF.'))));
    } finally {
      if (mounted) {
        setState(() => _exporting = false);
        if (!current()) {
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(
              content: Text(context.tr(
                  pl: 'Dane zmienione. Wygeneruj PDF ponownie.',
                  en: 'Inputs changed. Generate the PDF again.'))));
        }
      }
    }
  }

  Widget _field(TextEditingController c, String label,
      {String? unit, Key? key, bool signed = false}) {
    return TextField(
      key: key,
      controller: c,
      keyboardType: numberKeyboard(signed: signed),
      inputFormatters: numberInputFormatters(signed: signed),
      onChanged: (_) => _edit(() {
        if (c == _od) {
          final od = parseDecimal(_od.text);
          _dn = kPipeWalls
              .where((r) => od != null && (r.od - od).abs() < 0.05)
              .firstOrNull
              ?.dn;
        }
      }),
      decoration: InputDecoration(
        labelText: label,
        suffixText: unit,
        isDense: true,
        border: const OutlineInputBorder(),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final template = computeWrapTemplate(_input);
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: workshopAppBar(
        context,
        title: Text(context.tr(
            pl: 'Szablony 1:1 (Owijki)', en: '1:1 wrap templates')),
      ),
      body: WorkspaceBody(
        child: ListView(
          padding: EdgeInsets.fromLTRB(
              16, 12, 16, 24 + MediaQuery.viewPaddingOf(context).bottom),
          children: [
            Text(
              context.tr(
                  pl: 'Owijka na rurę do cięcia w warsztacie i w terenie. Działa bez sieci. Tabelę rzędnych da się przenieść miarką bez drukarki.',
                  en: 'Pipe wrap for shop and field cuts. Works offline. The ordinate table can be marked with a tape when no printer is at hand.'),
              style: TextStyle(color: scheme.onSurfaceVariant, height: 1.35),
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                ChoiceChip(
                  key: const ValueKey('wrap-mode-miter'),
                  label: Text(context.tr(pl: 'Cięcie skośne', en: 'Miter cut')),
                  selected: _mode == WrapMode.miter,
                  onSelected: (_) => _edit(() => _mode = WrapMode.miter),
                ),
                ChoiceChip(
                  key: const ValueKey('wrap-mode-saddle'),
                  label: Text(context.tr(pl: 'Siodło', en: 'Saddle')),
                  selected: _mode == WrapMode.saddle,
                  onSelected: (_) => _edit(() => _mode = WrapMode.saddle),
                ),
                ChoiceChip(
                  key: const ValueKey('wrap-mode-bend'),
                  label: Text(
                      context.tr(pl: 'Kolano segmentowe', en: 'Segmented bend')),
                  selected: _mode == WrapMode.segmentedBend,
                  onSelected: (_) =>
                      _edit(() => _mode = WrapMode.segmentedBend),
                ),
              ],
            ),
            const SizedBox(height: 12),
            QuoteSection(
              adaptToDark: true,
              title: context.tr(pl: 'Rura', en: 'Pipe'),
              children: [
                DropdownButtonFormField<int>(
                  key: ValueKey('wrap-dn-${_dn ?? 0}'),
                  initialValue: _dn,
                  isExpanded: true,
                  itemHeight: null,
                  decoration: const InputDecoration(
                    labelText: 'DN / NPS',
                    isDense: true,
                    border: OutlineInputBorder(),
                  ),
                  items: [
                    for (final row in kPipeWalls)
                      DropdownMenuItem(
                        value: row.dn,
                        child: Text(
                            'DN${row.dn}  ·  ${row.nps}"  ·  Ø${numText(row.od)}'),
                      ),
                  ],
                  onChanged: _pickDn,
                ),
                const SizedBox(height: 10),
                _field(_od, context.tr(pl: 'Średnica OD', en: 'Outside dia.'),
                    unit: 'mm', key: const ValueKey('wrap-od')),
                const SizedBox(height: 10),
                _field(
                    _wall, context.tr(pl: 'Grubość ścianki t', en: 'Wall t'),
                    unit: 'mm', key: const ValueKey('wrap-wall')),
                const SizedBox(height: 10),
                _field(_id, context.tr(pl: 'ID (opcjonalnie)', en: 'ID (optional)'),
                    unit: 'mm', key: const ValueKey('wrap-id')),
              ],
            ),
            if (_mode == WrapMode.miter)
              QuoteSection(
                adaptToDark: true,
                title: context.tr(pl: 'Cięcie skośne', en: 'Miter cut'),
                subtitle: context.tr(
                    pl: 'α liczone od płaszczyzny prostopadłej do osi. 0° na owijkach to gardło.',
                    en: 'α is measured from the plane square to the axis. 0° on the wrap is the throat.'),
                children: [
                  Wrap(spacing: 6, runSpacing: 6, children: [
                    for (final a in const [22.5, 30.0, 45.0, 60.0])
                      ChoiceChip(
                        key: ValueKey('wrap-angle-$a'),
                        label: Text('${_mm(a, d: 1)}°'),
                        selected: parseDecimal(_angle.text) == a,
                        onSelected: (_) =>
                            _edit(() => _angle.text = numText(a, decimals: 1)),
                      ),
                  ]),
                  const SizedBox(height: 10),
                  _field(_angle, context.tr(pl: 'Kąt cięcia α', en: 'Cut angle α'),
                      unit: '°', key: const ValueKey('wrap-angle')),
                  const SizedBox(height: 10),
                  _field(
                      _margin,
                      context.tr(
                          pl: 'Naddatek bazowy', en: 'Baseline allowance'),
                      unit: 'mm',
                      key: const ValueKey('wrap-margin')),
                ],
              ),
            if (_mode == WrapMode.saddle)
              QuoteSection(
                adaptToDark: true,
                title: context.tr(pl: 'Siodło', en: 'Saddle'),
                children: [
                  _field(
                      _header,
                      context.tr(pl: 'OD kolektora', en: 'Header OD'),
                      unit: 'mm',
                      key: const ValueKey('wrap-header')),
                  const SizedBox(height: 10),
                  Wrap(spacing: 6, runSpacing: 6, children: [
                    for (final a in const [90.0, 60.0, 45.0, 30.0])
                      ChoiceChip(
                        key: ValueKey('wrap-saddle-$a'),
                        label: Text('${a.toInt()}°'),
                        selected: parseDecimal(_saddleAngle.text) == a,
                        onSelected: (_) => _edit(
                            () => _saddleAngle.text = a.toInt().toString()),
                      ),
                  ]),
                  const SizedBox(height: 10),
                  _field(
                      _saddleAngle,
                      context.tr(pl: 'Kąt wpięcia θ', en: 'Branch angle θ'),
                      unit: '°',
                      key: const ValueKey('wrap-saddle-angle')),
                  const SizedBox(height: 10),
                  _field(
                      _offset,
                      context.tr(
                          pl: 'Przesunięcie osiowe', en: 'Axis offset'),
                      unit: 'mm',
                      signed: true,
                      key: const ValueKey('wrap-offset')),
                  const SizedBox(height: 10),
                  Wrap(spacing: 6, children: [
                    ChoiceChip(
                      key: const ValueKey('wrap-cut-od'),
                      label: Text(context.tr(
                          pl: 'Cięcie po OD', en: 'Cut on OD')),
                      selected: _cutDiameter == WrapCutDiameter.outside,
                      onSelected: (_) => _edit(
                          () => _cutDiameter = WrapCutDiameter.outside),
                    ),
                    ChoiceChip(
                      key: const ValueKey('wrap-cut-id'),
                      label: Text(context.tr(
                          pl: 'Cięcie po ID', en: 'Cut on ID')),
                      selected: _cutDiameter == WrapCutDiameter.inside,
                      onSelected: (_) =>
                          _edit(() => _cutDiameter = WrapCutDiameter.inside),
                    ),
                  ]),
                ],
              ),
            if (_mode == WrapMode.segmentedBend)
              QuoteSection(
                adaptToDark: true,
                title: context.tr(pl: 'Kolano segmentowe', en: 'Segmented bend'),
                children: [
                  Wrap(spacing: 6, runSpacing: 6, children: [
                    for (final a in const [90, 60, 45, 30])
                      ChoiceChip(
                        key: ValueKey('wrap-bend-$a'),
                        label: Text('$a°'),
                        selected: parseDecimal(_bendAngle.text) == a,
                        onSelected: (_) =>
                            _edit(() => _bendAngle.text = '$a'),
                      ),
                  ]),
                  const SizedBox(height: 10),
                  _field(
                      _bendAngle,
                      context.tr(pl: 'Kąt całkowity', en: 'Total angle'),
                      unit: '°',
                      key: const ValueKey('wrap-bend-angle')),
                  const SizedBox(height: 10),
                  Text(context.tr(pl: 'Liczba spoin', en: 'Weld count'),
                      style: TextStyle(color: scheme.onSurfaceVariant)),
                  const SizedBox(height: 6),
                  Wrap(spacing: 6, children: [
                    for (var w = 2; w <= 5; w++)
                      ChoiceChip(
                        key: ValueKey('wrap-welds-$w'),
                        label: Text('$w'),
                        selected: _welds == w,
                        onSelected: (_) => _edit(() => _welds = w),
                      ),
                  ]),
                  const SizedBox(height: 10),
                  _field(_radius, context.tr(pl: 'Promień R', en: 'Radius R'),
                      unit: 'mm', key: const ValueKey('wrap-radius')),
                ],
              ),
            QuoteSection(
              adaptToDark: true,
              title: context.tr(pl: 'Podział obwodu', en: 'Circumference split'),
              children: [
                Wrap(spacing: 6, runSpacing: 6, children: [
                  for (final n in const [12, 16, 24, 36])
                    ChoiceChip(
                      key: ValueKey('wrap-div-$n'),
                      label: Text('$n'),
                      selected: !_stepMode && _divisions == n,
                      onSelected: (_) => _edit(() {
                        _stepMode = false;
                        _divisions = n;
                      }),
                    ),
                  ChoiceChip(
                    key: const ValueKey('wrap-div-step'),
                    label: Text(context.tr(pl: 'co X mm', en: 'every X mm')),
                    selected: _stepMode,
                    onSelected: (_) => _edit(() => _stepMode = true),
                  ),
                ]),
                if (_stepMode) ...[
                  const SizedBox(height: 10),
                  _field(_step, context.tr(pl: 'Krok', en: 'Step'),
                      unit: 'mm', key: const ValueKey('wrap-step')),
                ],
                const SizedBox(height: 10),
                Wrap(spacing: 6, children: [
                  ChoiceChip(
                    key: const ValueKey('wrap-paper-a4'),
                    label: const Text('A4'),
                    selected: _paper == WrapPaper.a4,
                    onSelected: (_) => _edit(() => _paper = WrapPaper.a4),
                  ),
                  ChoiceChip(
                    key: const ValueKey('wrap-paper-a3'),
                    label: const Text('A3'),
                    selected: _paper == WrapPaper.a3,
                    onSelected: (_) => _edit(() => _paper = WrapPaper.a3),
                  ),
                ]),
              ],
            ),
            if (!template.isValid)
              QuoteNotice(
                adaptToDark: true,
                color: kFail,
                icon: Icons.error_outline,
                text: template.issues.map(_issueText).join('\n'),
              )
            else ...[
              QuoteSection(
                adaptToDark: true,
                title: context.tr(pl: 'Wynik', en: 'Result'),
                children: [
                  Readout(
                    adaptiveSurface: true,
                    hot: true,
                    label: context.tr(pl: 'Obwód π·OD', en: 'Wrap π·OD'),
                    value: _mm(template.circumferenceMm, d: 2),
                    unit: 'mm',
                  ),
                  const SizedBox(height: 10),
                  Readout(
                    adaptiveSurface: true,
                    label: context.tr(pl: 'Rzędna min / max', en: 'Ordinate min / max'),
                    value:
                        '${_mm(template.minYMm, d: 2)} / ${_mm(template.maxYMm, d: 2)}',
                    unit: 'mm',
                  ),
                  if (_mode != WrapMode.saddle) ...[
                    const SizedBox(height: 10),
                    Readout(
                      adaptiveSurface: true,
                      label: context.tr(
                          pl: 'Kąt cięcia od prostopadłej',
                          en: 'Cut angle from square'),
                      value: _mm(template.cutAngleDeg, d: 2),
                      unit: '°',
                    ),
                  ],
                  if (template.bend != null) ...[
                    const SizedBox(height: 8),
                    Text(
                      context.tr(
                          pl: 'Półsegment oś/gardło/grzbiet: ${_mm(template.bend!.halfCentreMm)} / ${_mm(template.bend!.halfThroatMm)} / ${_mm(template.bend!.halfHeelMm)} mm',
                          en: 'Half-segment centre/throat/heel: ${_mm(template.bend!.halfCentreMm)} / ${_mm(template.bend!.halfThroatMm)} / ${_mm(template.bend!.halfHeelMm)} mm'),
                    ),
                    if (template.bend!.midCentreMm != null)
                      Text(
                        context.tr(
                            pl: 'Segment środkowy × ${template.bend!.midCount}: ${_mm(template.bend!.midCentreMm!)} / ${_mm(template.bend!.midThroatMm!)} / ${_mm(template.bend!.midHeelMm!)} mm',
                            en: 'Middle segment × ${template.bend!.midCount}: ${_mm(template.bend!.midCentreMm!)} / ${_mm(template.bend!.midThroatMm!)} / ${_mm(template.bend!.midHeelMm!)} mm'),
                      ),
                  ],
                ],
              ),
              QuoteSection(
                adaptToDark: true,
                title: context.tr(
                    pl: 'Podgląd rozwinięcia', en: 'Unrolled preview'),
                subtitle: context.tr(
                    pl: 'X po obwodzie w mm, Y od linii bazowej. Osie 0° / 90° / 180° / 270°.',
                    en: 'X along the wrap in mm, Y from the baseline. Axes 0° / 90° / 180° / 270°.'),
                children: [
                  WrapAroundPreview(template: template),
                ],
              ),
              QuoteSection(
                adaptToDark: true,
                title: context.tr(
                    pl: 'Tabela rzędnych', en: 'Ordinate table'),
                subtitle: context.tr(
                    pl: 'Do trasowania bez drukarki: kąt, łuk x, wysokość y.',
                    en: 'For marking without a printer: angle, arc x, height y.'),
                children: [
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: DataTable(
                      key: const ValueKey('wrap-table'),
                      headingRowHeight: 36,
                      dataRowMinHeight: 32,
                      dataRowMaxHeight: 40,
                      columns: [
                        DataColumn(
                            label: Text(context.tr(pl: 'Kąt', en: 'Angle'))),
                        DataColumn(
                            label: Text(context.tr(pl: 'Znak', en: 'Mark'))),
                        DataColumn(label: Text('x mm')),
                        DataColumn(label: Text('y mm')),
                      ],
                      rows: [
                        for (final s in template.stations)
                          DataRow(cells: [
                            DataCell(Text('${_mm(s.phiDeg, d: 1)}°')),
                            DataCell(Text(s.mark)),
                            DataCell(Text(_mm(s.xMm, d: 2))),
                            DataCell(Text(_mm(s.yMm, d: 2))),
                          ]),
                      ],
                    ),
                  ),
                ],
              ),
              QuoteSection(
                adaptToDark: true,
                title: context.tr(pl: 'PDF 1:1', en: '1:1 PDF'),
                children: [
                  Text(context.tr(
                      pl: 'Arkusze ${_paper == WrapPaper.a4 ? 'A4' : 'A3'}: ${WrapPdfLayout.sheetCount(template, paper: _paper)}. Drukuj 100%, sprawdź kwadrat 50 × 50 mm.',
                      en: '${_paper == WrapPaper.a4 ? 'A4' : 'A3'} sheets: ${WrapPdfLayout.sheetCount(template, paper: _paper)}. Print 100%, check the 50 × 50 mm square.')),
                  const SizedBox(height: 10),
                  FilledButton.icon(
                    key: const ValueKey('wrap-export-pdf'),
                    onPressed: _exporting ? null : () => _export(template),
                    icon: const Icon(Icons.picture_as_pdf_outlined),
                    label: Text(context.tr(
                        pl: _exporting ? 'Przygotowuję PDF…' : 'Zapisz / udostępnij PDF',
                        en: _exporting ? 'Preparing PDF…' : 'Save / share PDF')),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}
