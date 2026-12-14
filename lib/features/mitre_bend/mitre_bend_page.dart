import '../../services/save_or_share_pdf.dart';
// Kolano segmentowe (lobster back): ile segmentów, pod jakim kątem ciąć,
// długości po osi / gardle / grzbiecie, rzędne szablonu do trasowania
// i szablon 1:1 do druku. Dla montera, który nie ma kolana na magazynie
// (albo ma rurę DN600, a kolano kosztuje fortunę).

import '../../widgets/workshop_app_bar.dart';
import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import '../../widgets/workspace_body.dart';
import 'package:flutter/services.dart';
import 'package:pdf/widgets.dart' as pw;

import '../../data/pipe_schedules.dart';

import '../../domain/fitter/mitre_bend.dart';
import '../../domain/quotes/quote_calculator.dart' show formatQty;
import '../../i18n/app_language.dart';
import '../../services/wrap_template_pdf.dart';
import '../../theme/app_theme.dart';
import '../../utils/clipboard_helper.dart';
import '../../utils/haptic.dart';
import '../../widgets/number_field.dart';
import '../../widgets/readout.dart';
import '../quotes/quote_widgets.dart';

class MitreBendPage extends StatefulWidget {
  const MitreBendPage({super.key});

  @override
  State<MitreBendPage> createState() => _MitreBendPageState();
}

class _MitreBendPageState extends State<MitreBendPage> {
  String _mm(double value, {int d = 1}) {
    final formatted = formatQty(value, decimals: d);
    return context.language == AppLanguage.en
        ? formatted.replaceAll(',', '.')
        : formatted;
  }

  final _od = TextEditingController(text: '168,3');
  final _angle = TextEditingController(text: '90');
  final _radius = TextEditingController();
  final _tangent = TextEditingController(text: '0');
  int? _dn = 150;
  int _welds = 3;

  /// Promień jako wielokrotność D (null = wpisany w mm).
  double? _radiusFactor = 1.5;
  bool _exporting = false;
  int _revision = 0;

  void _edit(VoidCallback change) {
    setState(() {
      _revision++;
      change();
    });
  }

  @override
  void dispose() {
    for (final c in [_od, _angle, _radius, _tangent]) {
      c.dispose();
    }
    super.dispose();
  }

  double get _odMm => parseDecimal(_od.text) ?? 0;

  double get _radiusMm => _radiusFactor != null
      ? _radiusFactor! * _odMm
      : (parseDecimal(_radius.text) ?? 0);

  MitreBendInput get _input => MitreBendInput(
        odMm: _odMm,
        bendAngleDeg: parseDecimal(_angle.text) ?? 0,
        welds: _welds,
        radiusMm: _radiusMm,
        tangentMm: parseDecimal(_tangent.text) ?? double.nan,
      );

  void _pickDn(int? dn) {
    final row = kPipeWalls.where((r) => r.dn == dn).firstOrNull;
    _edit(() {
      _dn = dn;
      if (row != null) _od.text = numText(row.od);
    });
  }

  String _problemText(MitreProblem p) => switch (p) {
        MitreProblem.od => context.tr(
            pl: 'Podaj średnicę zewnętrzną (do 3000 mm).',
            en: 'Enter the outside diameter (up to 3000 mm).'),
        MitreProblem.angle => context.tr(
            pl: 'Podaj kąt większy od 0° i do 180°. Przy jednej spoinie wybierz mniej niż 180°.',
            en: 'Enter an angle above 0° and up to 180°. Use less than 180° for one weld.'),
        MitreProblem.welds =>
          context.tr(pl: 'Od 1 do 12 spoin.', en: 'From 1 to 12 welds.'),
        MitreProblem.radius =>
          context.tr(pl: 'Podaj promień gięcia.', en: 'Enter the bend radius.'),
        MitreProblem.radiusTooSmall => context.tr(
            pl: 'Promień musi być większy niż połowa średnicy — inaczej '
                'segmenty nachodzą na siebie od strony gardła.',
            en: 'The radius must exceed half the diameter — otherwise the '
                'segments overlap on the throat side.'),
        MitreProblem.tangent => context.tr(
            pl: 'Podaj długość prostego odcinka w mm. Wpisz 0, jeśli go nie ma.',
            en: 'Enter the straight length in mm. Enter 0 if there is none.'),
        MitreProblem.tangentTooShort => _shortEndMessage(),
      };

  String _shortEndMessage() {
    final slant = _input.sharpSlantMm!;
    final next = ((slant * (1 + 1e-12) * 10).floor() + 1) / 10;
    return context.tr(
        pl: 'Przy jednym cięciu odcinek prosty musi być dłuższy. Przy dokładności 0,1 mm wpisz co najmniej ${_mm(next)} mm na każdym końcu.',
        en: 'For one weld, increase the straight length on each end to at least ${_mm(next)} mm at 0.1 mm precision.');
  }

  Future<void> _sharePdf(MitreBendResult r) async {
    if (_exporting) return;
    setState(() => _exporting = true);
    final revision = _revision;
    final language = AppLanguageScope.of(context);
    final en = language.value == AppLanguage.en;
    bool current() =>
        mounted &&
        revision == _revision &&
        (language.value == AppLanguage.en) == en;
    try {
      final spec = _templateSpec(r, en);
      final bytes = await buildWrapTemplatePdf(
        spec,
        font: pw.Font.ttf(
            await rootBundle.load('assets/fonts/Roboto-Regular.ttf')),
        bold:
            pw.Font.ttf(await rootBundle.load('assets/fonts/Roboto-Bold.ttf')),
        en: en,
        generatedAt: DateTime.now(),
      );
      if (!current()) return;
      String fileNumber(double value) =>
          formatQty(value, decimals: 3).replaceAll(',', '.');
      final dimensions =
          '${fileNumber(r.input.odMm)}mm_${fileNumber(r.input.bendAngleDeg)}deg'
          '${r.input.welds > 1 ? '_R${fileNumber(r.input.radiusMm)}' : ''}'
          '_T${fileNumber(r.input.tangentMm)}';
      final name = en
          ? 'mitred_bend_${dimensions}_${r.input.welds}w.pdf'
          : 'kolano_${dimensions}_${r.input.welds}sp.pdf';
      final delivered = await saveOrSharePdf(
        bytes,
        fileName: name,
        english: en,
        subject: en ? 'Mitred bend template' : 'Szablon kolana segmentowego',
        canDeliver: current,
      );
      if (current() && delivered.completed) await Haptic.saved();
    } catch (_) {
      if (!mounted || !current()) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(context.tr(
              pl: 'Nie udało się przygotować szablonu.',
              en: 'Could not prepare the template.'))));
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

  WrapTemplateSpec _templateSpec(MitreBendResult r, bool en) {
    String tr(String pl, String e) => en ? e : pl;
    final i = r.input;
    final pts = r.templatePoints(16);
    final orientation = tr(
        '+Y w stronę cięcia. Grube kreski co 90° od gardła (0°).',
        '+Y towards the cut. Thick lines every 90° from the throat (0°).');
    return WrapTemplateSpec(
      title: tr('Szablon cięcia — kolano segmentowe',
          'Cutting template — mitred bend'),
      summaryLines: [
        'OD ${_mm(i.odMm, d: 3)} mm · ${tr('kolano', 'bend')} ${_mm(i.bendAngleDeg, d: 3)}° · '
            '${tr('liczba spoin', 'weld count')}: ${i.welds}'
            '${i.welds > 1 ? ' · R ${_mm(i.radiusMm, d: 3)} mm' : ''}',
        '${tr('Kąt cięcia', 'Cut angle')} β = ${_mm(r.cutAngleDeg, d: 2)}° · '
            '${tr('różnica gardło–grzbiet na cięciu', 'throat–heel drop per cut')} '
            '${_mm(r.cutDropMm)} mm · ${tr('obwód', 'circumference')} ${_mm(r.circumferenceMm)} mm',
        '${tr('Odcinek prosty na każdym końcu', 'Straight length at each end')} ${_mm(i.tangentMm, d: 2)} mm · '
            '${tr('Suma po osi bez rzazów', 'Total centreline without kerfs')} ${_mm(r.pipeNeededMm)} mm',
        if (r.fullSegment != null)
          '${tr('Segment pełny', 'Full segment')} × ${r.fullSegments}: '
              '${tr('oś', 'centre')} ${_mm(r.fullSegment!.centreMm)} · '
              '${tr('gardło', 'throat')} ${_mm(r.fullSegment!.throatMm, d: 2)} · '
              '${tr('grzbiet', 'heel')} ${_mm(r.fullSegment!.heelMm)} mm',
        '${tr('Segment końcowy', 'End piece')} × 2: '
            '${tr('oś', 'centre')} ${_mm(r.endPiece.centreMm)} · '
            '${tr('gardło', 'throat')} ${_mm(r.endPiece.throatMm, d: 2)} · '
            '${tr('grzbiet', 'heel')} ${_mm(r.endPiece.heelMm)} mm',
      ],
      stripLengthMm: r.circumferenceMm,
      maxDepthMm: r.cutDropMm,
      depthAt: (x) => r.pointAt(x / r.circumferenceMm * 360).offsetMm,
      tableHeaders: [
        tr('Punkt', 'Point'),
        tr('Kąt od gardła', 'Angle from throat'),
        tr('Łuk od gardła (mm)', 'Arc from throat (mm)'),
        tr('Odsunięcie (mm)', 'Offset (mm)'),
      ],
      tableRows: [
        for (final (n, p) in pts.indexed)
          [
            '$n',
            '${_mm(p.phiDeg, d: 1)}°',
            _mm(p.arcMm),
            _mm(p.offsetMm),
          ],
      ],
      instructions: [
        tr(
            'Linia bazowa Y = 0 prostopadła do osi rury, przez punkt gardła (wewnętrzna strona łuku, 0°). '
                'Odsunięcie mierz od linii bazowej w stronę cięcia; X odmierzaj po obwodzie.',
            'Base line Y = 0 square to the pipe axis, through the throat point (inside of the bend, 0°). '
                'Measure the offset from the base line towards the cut; X runs round the circumference.'),
        if (r.fullSegment != null)
          tr(
              'Segment pełny: tak samo na obu końcach, grzbiety po tej samej stronie rury. '
                  'Kolejne segmenty z jednej rury: obracaj szablon o 180° — mniej odpadu.',
              'Full segment: the same on both ends, heels on the same side of the pipe. '
                  'Consecutive segments from one pipe: turn the template by 180° — less waste.'),
      ],
      note: tr(
          'Geometria powierzchni zewnętrznej — bez ukosowania, szczeliny i rzazu piły. '
              'W rurociągach ciśnieniowych kolano segmentowe tylko wtedy, gdy dopuszcza je projekt '
              '(ASME B31.3 §304.2.3).',
          'Outside-surface geometry — no bevel, gap or saw kerf. '
              'In pressure piping a mitred bend only where the design allows it (ASME B31.3 §304.2.3).'),
      tileHint: 'OD ${_mm(i.odMm, d: 3)} mm · β ${_mm(r.cutAngleDeg, d: 2)}° · '
          '${tr('spoiny', 'welds')} ${i.welds}   |   $orientation',
    );
  }

  Widget _numField(TextEditingController c, String label,
          {String? unit, String? helper, Key? key}) =>
      TextField(
        key: key,
        controller: c,
        keyboardType: numberKeyboard(signed: true),
        inputFormatters: numberInputFormatters(signed: true),
        onChanged: (_) => _edit(() {}),
        decoration: InputDecoration(
          labelText: label,
          suffixText: unit,
          helperText: helper,
          helperMaxLines: 5,
          isDense: true,
          border: const OutlineInputBorder(),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final en = context.language == AppLanguage.en;
    final input = _input;
    final problems = input.problems;
    final r = computeMitreBend(input);
    return Scaffold(
      appBar: workshopAppBar(context,
          title: Text(context.tr(pl: 'Kolano segmentowe', en: 'Mitred bend'))),
      body: WorkspaceBody(
          child: ListView(
        padding: EdgeInsets.fromLTRB(
            16, 12, 16, 24 + MediaQuery.viewPaddingOf(context).bottom),
        children: [
          QuoteSection(
            title: context.tr(pl: 'Rura', en: 'Pipe'),
            children: [
              DropdownButtonFormField<int>(
                key: ValueKey('mitre-dn-${_dn ?? 0}'),
                initialValue: _dn,
                isExpanded: true,
                itemHeight: null,
                selectedItemBuilder: (context) => [
                  for (final row in kPipeWalls)
                    Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: Text('DN${row.dn}  ·  ${row.nps}"',
                            maxLines: 1, overflow: TextOverflow.ellipsis)),
                ],
                hint: Text(context.tr(pl: 'Własna średnica', en: 'Custom OD')),
                decoration: const InputDecoration(
                    labelText: 'DN / NPS',
                    isDense: true,
                    border: OutlineInputBorder()),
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
              TextField(
                key: const ValueKey('mitre-od'),
                controller: _od,
                keyboardType: numberKeyboard(signed: true),
                inputFormatters: numberInputFormatters(signed: true),
                onChanged: (_) => _edit(() {
                  final od = parseDecimal(_od.text);
                  final row = kPipeWalls
                      .where((r) => od != null && r.od == od)
                      .firstOrNull;
                  _dn = row?.dn;
                }),
                decoration: InputDecoration(
                  labelText: context.tr(pl: 'Średnica OD', en: 'Outside dia.'),
                  suffixText: 'mm',
                  isDense: true,
                  border: const OutlineInputBorder(),
                ),
              ),
            ],
          ),
          QuoteSection(
            title: context.tr(pl: 'Kolano', en: 'Bend'),
            children: [
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final a in const [90, 60, 45, 30])
                    ChoiceChip(
                      key: ValueKey('mitre-angle-$a'),
                      label: Text('$a°'),
                      selected: parseDecimal(_angle.text) == a,
                      onSelected: (_) => _edit(() => _angle.text = '$a'),
                    ),
                ],
              ),
              const SizedBox(height: 10),
              _numField(_angle, context.tr(pl: 'Kąt kolana', en: 'Bend angle'),
                  unit: '°', key: const ValueKey('mitre-angle')),
              const SizedBox(height: 14),
              Text(
                  context.tr(
                      pl: 'Liczba spoin (cięć)', en: 'Number of welds (cuts)'),
                  style: const TextStyle(color: kTextSec, fontSize: 13)),
              const SizedBox(height: 6),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (var w = 1; w <= 12; w++)
                    ChoiceChip(
                      key: ValueKey('mitre-welds-$w'),
                      label: Text('$w'),
                      selected: _welds == w,
                      onSelected: (_) => _edit(() => _welds = w),
                    ),
                ],
              ),
              const SizedBox(height: 4),
              Text(
                _welds == 1
                    ? context.tr(
                        pl:
                            'Jedno cięcie: dwa kawałki, kolano ostre (bez promienia).',
                        en: 'One cut: two pieces, a sharp bend (no radius).')
                    : context.tr(
                        pl: '${_welds - 1} segm. pełne + 2 końcowe (połówki).',
                        en: '${_welds - 1} full segment(s) + 2 end pieces (halves).'),
                style: const TextStyle(fontSize: 12, color: kTextMut),
              ),
              if (_welds > 1) ...[
                const SizedBox(height: 14),
                Text(
                    context.tr(
                        pl: 'Promień gięcia (po osi)',
                        en: 'Bend radius (centreline)'),
                    style: const TextStyle(color: kTextSec, fontSize: 13)),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final f in const [1.0, 1.5, 2.0, 3.0])
                      ChoiceChip(
                        key: ValueKey('mitre-r-$f'),
                        label: Text('${_mm(f)} × OD'),
                        selected: _radiusFactor == f,
                        onSelected: (_) => _edit(() => _radiusFactor = f),
                      ),
                    ChoiceChip(
                      key: const ValueKey('mitre-r-mm'),
                      label: Text(context.tr(pl: 'w mm', en: 'in mm')),
                      selected: _radiusFactor == null,
                      onSelected: (_) => _edit(() {
                        if (_radiusFactor != null) {
                          _radius.text = _odMm > 0 ? _mm(_radiusMm, d: 6) : '';
                        }
                        _radiusFactor = null;
                      }),
                    ),
                  ],
                ),
                if (_radiusFactor == null) ...[
                  const SizedBox(height: 10),
                  _numField(
                      _radius, context.tr(pl: 'Promień R', en: 'Radius R'),
                      unit: 'mm', key: const ValueKey('mitre-radius')),
                ] else
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(
                        'R = ${_mm(_radiusFactor!)} × OD = ${_mm(_radiusMm, d: 3)} mm',
                        style: const TextStyle(fontSize: 12, color: kTextMut)),
                  ),
              ],
              const SizedBox(height: 14),
              _numField(
                _tangent,
                context.tr(
                    pl: 'Prosty odcinek na końcach',
                    en: 'Straight length at the ends'),
                unit: 'mm',
                helper: context.tr(
                    pl: _welds == 1
                        ? 'Od prostego końca do osi spoiny, po obu stronach.'
                        : 'Wymiar dla jednego końca. Dodajemy go po obu stronach.',
                    en: _welds == 1
                        ? 'From each square end to the centre of the joint.'
                        : 'Enter the length for one end. It is added on both sides.'),
                key: const ValueKey('mitre-tangent'),
              ),
            ],
          ),
          if (problems.isNotEmpty || r == null)
            QuoteNotice(
              color: kFail,
              icon: Icons.error_outline,
              text: problems.isEmpty
                  ? context.tr(
                      pl: 'Wynik poza zakresem. Sprawdź wymiary.',
                      en: 'Result out of range. Check dimensions.')
                  : problems.map(_problemText).join('\n'),
            )
          else ...[
            QuoteSection(
              title: context.tr(pl: 'Cięcie', en: 'Cut'),
              children: [
                Readout(
                  label: context.tr(
                      pl: 'Kąt cięcia β (od prostopadłej)',
                      en: 'Cut angle β (from square)'),
                  value: _mm(r.cutAngleDeg, d: 2),
                  unit: context.tr(
                      pl: '° · ustaw piłę / palnik',
                      en: '° · set the saw / torch'),
                  hot: true,
                ),
                const SizedBox(height: 12),
                _kv(
                    context.tr(
                        pl: 'Zmiana kierunku na spoinie', en: 'Turn per weld'),
                    '${_mm(r.jointDeflectionDeg, d: 2)}°'),
                _kv(
                    context.tr(
                        pl: 'Różnica gardło–grzbiet na jednym cięciu',
                        en: 'Throat–heel drop per cut'),
                    '${_mm(r.cutDropMm)} mm'),
                _kv(
                    context.tr(
                        pl: 'Długość jednej spoiny', en: 'Length of one weld'),
                    '${_mm(r.weldLengthMm, d: 0)} mm'),
                _kv(
                    context.tr(
                        pl: 'Rura do zużycia (po osi)',
                        en: 'Pipe needed (centreline)'),
                    '${_mm(r.pipeNeededMm)} mm + ${context.tr(pl: 'rzazy', en: 'kerfs')}'),
              ],
            ),
            QuoteSection(
              title: context.tr(pl: 'Segmenty', en: 'Segments'),
              children: [
                _BendDiagram(result: r),
                const SizedBox(height: 12),
                _pieceTable(context, r, en),
              ],
            ),
            QuoteSection(
              title: context.tr(
                  pl: 'Szablon do trasowania', en: 'Marking template'),
              subtitle: context.tr(
                  pl: 'Łuk i odsunięcie w mm. Zacznij od gardła (0°). Grzbiet jest przy 180°.',
                  en: 'Arc and offset in mm. Start at the throat (0°). The heel is at 180°.'),
              children: [
                _ordinates(context, r),
                const SizedBox(height: 12),
                _printTemplate(context, r),
              ],
            ),
            QuoteNotice(
              text: context.tr(
                  pl: 'Geometria powierzchni zewnętrznej — bez ukosowania, szczeliny i rzazu. '
                      'W rurociągach ciśnieniowych kolano segmentowe tylko wtedy, gdy dopuszcza je '
                      'projekt (ASME B31.3 §304.2.3 — obliczenie i ograniczenia kąta).',
                  en: 'Outside-surface geometry — no bevel, gap or kerf. In pressure piping a mitred '
                      'bend only where the design allows it (ASME B31.3 §304.2.3 — calculation and '
                      'angle limits).'),
            ),
          ],
        ],
      )),
    );
  }

  Widget _printTemplate(BuildContext context, MitreBendResult r) {
    final grid = WrapTileLayout.wrapGrid(r.circumferenceMm, r.cutDropMm);
    final count = grid.columns * grid.rows;
    const limit = WrapTileLayout.maxTiles;
    if (count > limit) {
      return QuoteNotice(
        text: context.tr(
            pl: 'Szablon wymaga $count arkuszy A4. Limit to $limit arkuszy. Skorzystaj z tabeli powyżej.',
            en: 'This template requires $count A4 sheets. The limit is $limit sheets. Use the table above.'),
      );
    }
    final layout = '${grid.columns} × ${grid.rows}';
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Wrap(spacing: 10, alignment: WrapAlignment.spaceBetween, children: [
        Text(
            context.tr(
                pl: count == 1 ? 'Arkusz A4' : 'Arkusze A4 do sklejenia',
                en: count == 1 ? 'A4 sheet' : 'A4 sheets to join'),
            style: Theme.of(context).textTheme.titleSmall),
        Text(layout,
            style:
                Theme.of(context).textTheme.titleSmall?.copyWith(color: kArc)),
      ]),
      const SizedBox(height: 4),
      Text(
          context.tr(
              pl: 'Drukuj ${count == 1 ? 'stronę 2' : 'strony 2–${count + 1}'} w skali 100%. Sprawdź podziałki 100 mm.',
              en: 'Print ${count == 1 ? 'page 2' : 'pages 2–${count + 1}'} at 100%. Check the 100 mm bars.'),
          style: Theme.of(context).textTheme.bodyMedium),
      const SizedBox(height: 12),
      FilledButton.icon(
        key: const ValueKey('mitre-pdf'),
        style: FilledButton.styleFrom(
            disabledForegroundColor: kTextSec,
            minimumSize: const Size.fromHeight(52),
            backgroundColor: kArc,
            foregroundColor: kOnArc),
        onPressed: _exporting ? null : () => unawaited(_sharePdf(r)),
        icon: _exporting
            ? const SizedBox.square(
                dimension: 18, child: CircularProgressIndicator(strokeWidth: 2))
            : const Icon(Icons.print_outlined),
        label: Text(
            _exporting
                ? context.tr(pl: 'Przygotowuję PDF…', en: 'Preparing PDF…')
                : context.tr(pl: 'Szablon 1:1 (PDF)', en: '1:1 template (PDF)'),
            textAlign: TextAlign.center,
            style: const TextStyle(fontWeight: FontWeight.w800)),
      ),
    ]);
  }

  Widget _kv(String k, String v) => CopyOnLongPress(
        value: v,
        label: k,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: SizedBox(
              width: double.infinity,
              child: Wrap(
                spacing: 10,
                runSpacing: 2,
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(k,
                      style: const TextStyle(fontSize: 13.5, color: kTextSec)),
                  Text(v,
                      style: const TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                          fontFeatures: [FontFeature.tabularFigures()])),
                ],
              )),
        ),
      );

  Widget _pieceTable(BuildContext context, MitreBendResult r, bool en) {
    TableRow row(List<String> cells, {bool head = false}) => TableRow(
          children: [
            for (final c in cells)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 4),
                child: Text(c,
                    textAlign:
                        c == cells.first ? TextAlign.left : TextAlign.right,
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: head ? FontWeight.w800 : FontWeight.w600,
                      color: head ? kTextSec : kText,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    )),
              ),
          ],
        );
    final scale = MediaQuery.textScalerOf(context).scale(13.5) / 13.5;
    final longest = _mm(r.fullSegment == null
            ? r.endPiece.heelMm
            : math.max(r.endPiece.heelMm, r.fullSegment!.heelMm))
        .length;
    return LayoutBuilder(builder: (context, box) {
      if (box.maxWidth < math.max(345, 120 + longest * 26) * scale) {
        Widget piece(String label, MitrePiece piece) => Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(label,
                    style: Theme.of(context)
                        .textTheme
                        .titleMedium
                        ?.copyWith(color: kArc)),
                _kv(en ? 'Centre' : 'Oś', '${_mm(piece.centreMm)} mm'),
                _kv(en ? 'Throat' : 'Gardło',
                    '${_mm(piece.throatMm, d: 2)} mm'),
                _kv(en ? 'Heel' : 'Grzbiet', '${_mm(piece.heelMm)} mm'),
              ],
            );
        return Column(children: [
          if (r.fullSegment case final full?) ...[
            piece(en ? 'Full × ${r.fullSegments}' : 'Pełny × ${r.fullSegments}',
                full),
            const Divider(height: 24),
          ],
          piece(en ? 'End × 2' : 'Końcowy × 2', r.endPiece),
        ]);
      }
      return Table(
        columnWidths: const {0: FlexColumnWidth(1.6)},
        border: const TableBorder(
            horizontalInside: BorderSide(color: kBorder, width: 1)),
        children: [
          row([
            context.tr(pl: 'mm', en: 'mm'),
            context.tr(pl: 'oś', en: 'centre'),
            context.tr(pl: 'gardło', en: 'throat'),
            context.tr(pl: 'grzbiet', en: 'heel'),
          ], head: true),
          if (r.fullSegment != null)
            row([
              context.tr(
                  pl: 'Pełny × ${r.fullSegments}',
                  en: 'Full × ${r.fullSegments}'),
              _mm(r.fullSegment!.centreMm),
              _mm(r.fullSegment!.throatMm, d: 2),
              _mm(r.fullSegment!.heelMm),
            ]),
          row([
            context.tr(pl: 'Końcowy × 2', en: 'End × 2'),
            _mm(r.endPiece.centreMm),
            _mm(r.endPiece.throatMm, d: 2),
            _mm(r.endPiece.heelMm),
          ]),
        ],
      );
    });
  }

  Widget _ordinates(BuildContext context, MitreBendResult r) {
    final pts = r.templatePoints(16);
    final prefix =
        'OD ${_mm(r.input.odMm, d: 3)} mm · β ${_mm(r.cutAngleDeg, d: 2)}°';
    final legend = context.tr(
        pl: 'Kąt od gardła · łuk → odsunięcie (mm)',
        en: 'Angle from throat · arc → offset (mm)');
    final rows = pts
        .map((p) =>
            '${_mm(p.phiDeg, d: 1)}°: ${_mm(p.arcMm)} → ${_mm(p.offsetMm)} mm')
        .join('\n');
    return CopyOnLongPress(
      value: '$prefix\n$legend\n$rows',
      label: context.tr(pl: 'Rzędne szablonu', en: 'Template ordinates'),
      child: LayoutBuilder(builder: (context, box) {
        final numbered =
            box.maxWidth >= 260 * MediaQuery.textScalerOf(context).scale(1);
        return SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: ConstrainedBox(
                constraints: BoxConstraints(minWidth: box.maxWidth),
                child: Table(
                  columnWidths:
                      numbered ? const {0: IntrinsicColumnWidth()} : null,
                  defaultColumnWidth: const IntrinsicColumnWidth(flex: 1),
                  border: const TableBorder(
                      horizontalInside: BorderSide(color: kBorder, width: 0.6)),
                  children: [
                    TableRow(children: [
                      for (final h in [
                        if (numbered) '#',
                        context.tr(pl: 'kąt', en: 'angle'),
                        context.tr(pl: 'łuk', en: 'arc'),
                        context.tr(pl: 'odsun.', en: 'offset'),
                      ])
                        Padding(
                          padding: const EdgeInsets.symmetric(
                              vertical: 6, horizontal: 5),
                          child: Text(h,
                              textAlign: TextAlign.right,
                              style: const TextStyle(
                                  color: kTextMut,
                                  fontSize: 12,
                                  fontWeight: FontWeight.w700)),
                        ),
                    ]),
                    for (final (n, p) in pts.indexed)
                      TableRow(children: [
                        for (final c in [
                          if (numbered) '$n',
                          '${_mm(p.phiDeg, d: 1)}°',
                          _mm(p.arcMm),
                          _mm(p.offsetMm),
                        ])
                          Padding(
                            padding: const EdgeInsets.symmetric(
                                vertical: 5, horizontal: 5),
                            child: Text(c,
                                textAlign: TextAlign.right,
                                style: TextStyle(
                                  fontSize: 13.5,
                                  color: n % 4 == 0 ? kArc : kText,
                                  fontWeight: FontWeight.w600,
                                  fontFeatures: const [
                                    FontFeature.tabularFigures()
                                  ],
                                )),
                          ),
                      ]),
                  ],
                )));
      }),
    );
  }
}

/// Rysunek kolana: segmenty jako czworoboki wzdłuż łamanej osi.
class _BendDiagram extends StatelessWidget {
  final MitreBendResult result;
  const _BendDiagram({required this.result});

  @override
  Widget build(BuildContext context) {
    return AspectRatio(
      aspectRatio: 1.4,
      child: CustomPaint(painter: _BendPainter(result)),
    );
  }
}

class _BendPainter extends CustomPainter {
  final MitreBendResult r;
  _BendPainter(this.r);

  @override
  void paint(Canvas canvas, Size size) {
    final i = r.input;
    final half = i.odMm / 2;
    final alpha = r.jointDeflectionDeg * math.pi / 180;
    final beta = r.cutAngleDeg * math.pi / 180;
    // Długości kolejnych kawałków po osi.
    final lengths = <double>[
      r.endPiece.centreMm,
      for (var k = 0; k < r.fullSegments; k++) r.fullSegment!.centreMm,
      r.endPiece.centreMm,
    ];
    // Punkty osi i kierunki; zakręt w lewo (gardło po lewej).
    var dir = 0.0;
    var p = Offset.zero;
    final axis = <Offset>[p];
    final dirs = <double>[];
    for (var k = 0; k < lengths.length; k++) {
      dirs.add(dir);
      p = p + Offset(math.cos(dir), math.sin(dir)) * lengths[k];
      axis.add(p);
      if (k < lengths.length - 1) dir += alpha;
    }
    // Krawędzie cięcia w punktach spoin (dwusieczna), proste na końcach.
    List<Offset> cutAt(int k) {
      final d = k == 0
          ? dirs.first
          : k == axis.length - 1
              ? dirs.last
              : (dirs[k - 1] + dirs[k]) / 2;
      final n = Offset(-math.sin(d), math.cos(d));
      final reach =
          (k == 0 || k == axis.length - 1) ? half : half / math.cos(beta);
      return [axis[k] + n * reach, axis[k] - n * reach];
    }

    final cuts = [for (var k = 0; k < axis.length; k++) cutAt(k)];
    final all = [for (final c in cuts) ...c];
    var minX = all.first.dx, maxX = all.first.dx;
    var minY = all.first.dy, maxY = all.first.dy;
    for (final o in all) {
      minX = math.min(minX, o.dx);
      maxX = math.max(maxX, o.dx);
      minY = math.min(minY, o.dy);
      maxY = math.max(maxY, o.dy);
    }
    const pad = 12.0;
    final s = math.min((size.width - 2 * pad) / math.max(maxX - minX, 1),
        (size.height - 2 * pad) / math.max(maxY - minY, 1));
    // Oś Y ekranu w dół — odwracamy, żeby kolano szło w górę.
    Offset map(Offset o) => Offset(
          pad +
              (o.dx - minX) * s +
              ((size.width - 2 * pad) - (maxX - minX) * s) / 2,
          size.height -
              pad -
              (o.dy - minY) * s -
              ((size.height - 2 * pad) - (maxY - minY) * s) / 2,
        );
    final fill = Paint()..style = PaintingStyle.fill;
    final stroke = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2
      ..color = kText;
    for (var k = 0; k < lengths.length; k++) {
      final a = cuts[k], b = cuts[k + 1];
      final path = Path()
        ..moveTo(map(a[0]).dx, map(a[0]).dy)
        ..lineTo(map(b[0]).dx, map(b[0]).dy)
        ..lineTo(map(b[1]).dx, map(b[1]).dy)
        ..lineTo(map(a[1]).dx, map(a[1]).dy)
        ..close();
      fill.color = (k == 0 || k == lengths.length - 1)
          ? kTextMut.withValues(alpha: 0.25)
          : kArc.withValues(alpha: k.isEven ? 0.28 : 0.18);
      canvas.drawPath(path, fill);
      canvas.drawPath(path, stroke);
    }
    // Spoiny na granicach segmentów.
    final weld = Paint()
      ..color = kArc
      ..strokeWidth = 4
      ..strokeCap = StrokeCap.round;
    for (var k = 1; k < cuts.length - 1; k++) {
      canvas.drawLine(map(cuts[k][0]), map(cuts[k][1]), weld);
    }
    // Oś.
    final axisPaint = Paint()
      ..color = kTextSec
      ..strokeWidth = 1;
    for (var k = 0; k < axis.length - 1; k++) {
      canvas.drawLine(map(axis[k]), map(axis[k + 1]), axisPaint);
    }
  }

  @override
  bool shouldRepaint(_BendPainter old) => old.r != r;
}
