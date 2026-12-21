// Kalkulator kołnierzy, śrub i dokręcania — EN 1092-1 (PN) i ASME B16.5
// (Class 150/300/600). Wybór DN/NPS i PN/klasy → śruby, podziałowa, otwory,
// długość, klucz, moment orientacyjny i kolejność na krzyż 30/60/100 %.
//
// Tabele i źródła: lib/domain/flange/flange_joint_tables.dart
// Arytmetyka: lib/domain/flange/flange_joint_calc.dart

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:share_plus/share_plus.dart';

import '../../domain/bolting/bolt_torque.dart';
import '../../domain/flange/flange_joint_calc.dart';
import '../../domain/flange/flange_joint_tables.dart';
import '../../domain/quotes/quote_calculator.dart' show formatQty;
import '../../i18n/app_language.dart';
import '../../theme/app_theme.dart';
import '../../utils/clipboard_helper.dart';
import '../../widgets/field_caption.dart';
import '../../widgets/number_field.dart';
import '../../widgets/readout.dart';
import '../../widgets/workshop_app_bar.dart';
import '../../widgets/workshop_calculation.dart';
import '../../widgets/workspace_body.dart';
import '../quotes/quote_widgets.dart';

typedef FlangeJointShareText = Future<void> Function(String text, String subject);

Future<void> _defaultShare(String text, String subject) async {
  await Share.share(text, subject: subject);
}

class FlangeJointPage extends StatefulWidget {
  const FlangeJointPage({super.key, this.shareText = _defaultShare});

  final FlangeJointShareText shareText;

  @override
  State<FlangeJointPage> createState() => _FlangeJointPageState();
}

class _FlangeJointPageState extends State<FlangeJointPage> {
  FlangeStandard _standard = FlangeStandard.en1092;
  int _rating = 16;
  int _dn = 100;
  bool _studs = true;
  String _grade = '8.8';
  String _lube = 'cu_anti_seize';
  final _gasket = TextEditingController(text: '2');
  final _thickness = TextEditingController();
  final _k = TextEditingController(text: '0,16');
  final _preload = TextEditingController(text: '0,70');
  bool _sharing = false;

  bool get _en => context.language == AppLanguage.en;

  @override
  void dispose() {
    _gasket.dispose();
    _thickness.dispose();
    _k.dispose();
    _preload.dispose();
    super.dispose();
  }

  List<int> get _ratings =>
      _standard == FlangeStandard.en1092 ? kEnRatings : kAsmeRatings;

  List<int> get _dns => flangeDns(_standard, _rating);

  void _setStandard(FlangeStandard s) {
    setState(() {
      _standard = s;
      _rating = s == FlangeStandard.en1092 ? 16 : 150;
      _dn = 100;
      _grade = s == FlangeStandard.en1092 ? '8.8' : 'B7';
      _gasket.text = s == FlangeStandard.en1092 ? '2' : '1,6';
      _thickness.clear();
    });
  }

  void _setRating(int r) {
    setState(() {
      _rating = r;
      if (!_dns.contains(_dn)) _dn = _dns.first;
    });
  }

  void _applyLube(String id) {
    setState(() {
      _lube = id;
      final k = kBoltNutFactors[id];
      if (k != null) {
        _k.text = formatQty(k, decimals: 2, english: _en);
      }
    });
  }

  double? _parse(TextEditingController c) {
    final t = c.text.trim();
    if (t.isEmpty) return null;
    return parseDecimal(t);
  }

  FlangeJointOutcome _outcome() {
    final gasket = _parse(_gasket);
    final k = _parse(_k);
    final preload = _parse(_preload);
    final thickText = _thickness.text.trim();
    final thick = thickText.isEmpty ? null : parseDecimal(thickText);
    return computeFlangeJoint(FlangeJointInput(
      standard: _standard,
      dn: _dn,
      rating: _rating,
      gasketMm: gasket ?? double.nan,
      thicknessOverrideMm: thickText.isEmpty ? null : (thick ?? double.nan),
      studs: _studs,
      nutFactor: k ?? double.nan,
      preloadFraction: preload ?? double.nan,
      grade: _grade,
    ));
  }

  String _problem(FlangeJointProblem p) => switch (p) {
        FlangeJointProblem.unknownFlange => context.tr(
            pl: 'Tego DN / PN albo NPS / klasy nie ma w tabeli.',
            en: 'This DN / PN or NPS / class is not in the table.'),
        FlangeJointProblem.gasketInvalid => context.tr(
            pl: 'Grubość uszczelki: liczba 0…40 mm, bez NaN i nieskończoności.',
            en: 'Gasket thickness: a number from 0 to 40 mm, not NaN or infinity.'),
        FlangeJointProblem.thicknessInvalid => context.tr(
            pl: 'Grubość kołnierza: liczba większa od 0 i nie większa niż 200 mm.',
            en: 'Flange thickness: a number greater than 0 and at most 200 mm.'),
        FlangeJointProblem.nutFactorInvalid => context.tr(
            pl: 'Współczynnik tarcia K: liczba od 0,08 do 0,30.',
            en: 'Nut factor K: a number from 0.08 to 0.30.'),
        FlangeJointProblem.preloadInvalid => context.tr(
            pl: 'Ułamek napięcia: liczba od 0,30 do 0,90.',
            en: 'Preload fraction: a number from 0.30 to 0.90.'),
        FlangeJointProblem.torqueFailed => context.tr(
            pl: 'Nie da się policzyć momentu dla tej śruby i gatunku.',
            en: 'Torque cannot be calculated for this bolt and grade.'),
      };

  String _n(double v, [int d = 1]) => formatQty(v, decimals: d, english: _en);

  Future<void> _share(FlangeJointResult r) async {
    if (_sharing) return;
    setState(() => _sharing = true);
    try {
      await widget.shareText(
        flangeJointShareText(r, en: _en),
        _en ? 'Flange joint' : 'Połączenie kołnierzowe',
      );
    } finally {
      if (mounted) setState(() => _sharing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final outcome = _outcome();
    final ok = outcome is FlangeJointOk ? outcome.result : null;
    final bad = outcome is FlangeJointInvalid ? outcome.problems : const <FlangeJointProblem>[];

    return Scaffold(
      appBar: workshopAppBar(
        context,
        title: Text(context.tr(
            pl: 'Kołnierze, śruby i dokręcanie',
            en: 'Flanges, bolts and tightening')),
      ),
      body: WorkspaceBody(
        child: ListView(
          key: const ValueKey('fj-list'),
          padding: EdgeInsets.fromLTRB(
              16, 12, 16, 24 + MediaQuery.viewPaddingOf(context).bottom),
          children: [
            QuoteNotice(
              key: const ValueKey('fj-warning'),
              adaptToDark: true,
              color: kWarn,
              icon: Icons.warning_amber_outlined,
              text: context.tr(
                pl: 'Momenty są orientacyjne. Obowiązuje procedura projektowa, '
                    'karta smaru i instrukcja złącza. Tabele nie zastępują normy.',
                en: 'Torques are indicative. Follow the design procedure, '
                    'lubricant chart and joint instruction. Tables do not replace the standard.',
              ),
            ),
            Text(
              context.tr(pl: kFlangeJointSourcesPl, en: kFlangeJointSourcesEn),
              style: TextStyle(
                  fontSize: 12.5, color: context.calcTextMut, height: 1.35),
            ),
            const SizedBox(height: 12),
            _section(context.tr(pl: 'Norma', en: 'Standard')),
            Wrap(spacing: 8, runSpacing: 8, children: [
              _chip('fj-std-en', 'EN 1092-1 (PN)',
                  _standard == FlangeStandard.en1092,
                  () => _setStandard(FlangeStandard.en1092)),
              _chip('fj-std-asme', 'ASME B16.5',
                  _standard == FlangeStandard.asmeB165,
                  () => _setStandard(FlangeStandard.asmeB165)),
            ]),
            const SizedBox(height: 12),
            _section(_standard == FlangeStandard.en1092
                ? context.tr(pl: 'PN', en: 'PN')
                : context.tr(pl: 'Klasa', en: 'Class')),
            Wrap(spacing: 8, runSpacing: 8, children: [
              for (final r in _ratings)
                _chip(
                  'fj-rating-$r',
                  _standard == FlangeStandard.en1092 ? 'PN$r' : 'Class $r',
                  _rating == r,
                  () => _setRating(r),
                ),
            ]),
            const SizedBox(height: 12),
            _dropdown(
              key: 'fj-dn',
              label: _standard == FlangeStandard.en1092
                  ? context.tr(pl: 'DN', en: 'DN')
                  : context.tr(pl: 'NPS / DN', en: 'NPS / DN'),
              value: _dn,
              items: [
                for (final d in _dns)
                  DropdownMenuItem(
                    value: d,
                    child: Text(_dnLabel(d)),
                  ),
              ],
              onChanged: (v) => setState(() => _dn = v!),
            ),
            const SizedBox(height: 12),
            _section(context.tr(pl: 'Śruby', en: 'Bolts')),
            Wrap(spacing: 8, runSpacing: 8, children: [
              _chip('fj-studs', context.tr(pl: 'Szpilki + 2 nakrętki', en: 'Studs + 2 nuts'),
                  _studs, () => setState(() => _studs = true)),
              _chip('fj-bolts', context.tr(pl: 'Śruba + 1 nakrętka', en: 'Bolt + 1 nut'),
                  !_studs, () => setState(() => _studs = false)),
            ]),
            const SizedBox(height: 12),
            _field(
              key: 'fj-gasket',
              controller: _gasket,
              label: context.tr(pl: 'Grubość uszczelki', en: 'Gasket thickness'),
              unit: 'mm',
              error: bad.contains(FlangeJointProblem.gasketInvalid)
                  ? _problem(FlangeJointProblem.gasketInvalid)
                  : null,
            ),
            const SizedBox(height: 10),
            _field(
              key: 'fj-thickness',
              controller: _thickness,
              label: context.tr(
                  pl: 'Grubość kołnierza (puste = z tabeli, typ 11 / RF)',
                  en: 'Flange thickness (empty = table, type 11 / RF)'),
              unit: 'mm',
              error: bad.contains(FlangeJointProblem.thicknessInvalid)
                  ? _problem(FlangeJointProblem.thicknessInvalid)
                  : null,
            ),
            const SizedBox(height: 12),
            _section(context.tr(pl: 'Gatunek śruby', en: 'Bolt grade')),
            Wrap(spacing: 8, runSpacing: 8, children: [
              if (_standard == FlangeStandard.en1092) ...[
                _chip('fj-grade-88', '8.8', _grade == '8.8',
                    () => setState(() => _grade = '8.8')),
                _chip('fj-grade-109', '10.9', _grade == '10.9',
                    () => setState(() => _grade = '10.9')),
              ] else ...[
                for (final g in kBoltGradeSmysMpa.keys)
                  _chip('fj-grade-$g', g, _grade == g,
                      () => setState(() => _grade = g)),
              ],
            ]),
            const SizedBox(height: 12),
            _section(context.tr(pl: 'Smar / tarcie', en: 'Lubricant / friction')),
            Wrap(spacing: 8, runSpacing: 8, children: [
              _chip('fj-lube-dry', context.tr(pl: 'Na sucho', en: 'Dry'),
                  _lube == 'dry', () => _applyLube('dry')),
              _chip('fj-lube-oil', context.tr(pl: 'Olej', en: 'Oil'),
                  _lube == 'oil', () => _applyLube('oil')),
              _chip('fj-lube-cu', context.tr(pl: 'Pasta Cu', en: 'Cu paste'),
                  _lube == 'cu_anti_seize', () => _applyLube('cu_anti_seize')),
              _chip('fj-lube-ni', context.tr(pl: 'Pasta Ni', en: 'Ni paste'),
                  _lube == 'ni_anti_seize', () => _applyLube('ni_anti_seize')),
              _chip('fj-lube-mo', context.tr(pl: 'Pasta Mo', en: 'Mo paste'),
                  _lube == 'moly_paste', () => _applyLube('moly_paste')),
            ]),
            const SizedBox(height: 10),
            _field(
              key: 'fj-k',
              controller: _k,
              label: context.tr(
                  pl: 'Współczynnik tarcia K (edytowalny)',
                  en: 'Nut factor K (editable)'),
              error: bad.contains(FlangeJointProblem.nutFactorInvalid)
                  ? _problem(FlangeJointProblem.nutFactorInvalid)
                  : null,
            ),
            const SizedBox(height: 10),
            _field(
              key: 'fj-preload',
              controller: _preload,
              label: context.tr(
                  pl: 'Ułamek granicy plastyczności',
                  en: 'Yield-strength fraction'),
              error: bad.contains(FlangeJointProblem.preloadInvalid)
                  ? _problem(FlangeJointProblem.preloadInvalid)
                  : null,
            ),
            if (bad.isNotEmpty) ...[
              const SizedBox(height: 12),
              QuoteNotice(
                key: const ValueKey('fj-error'),
                adaptToDark: true,
                color: kFail,
                icon: Icons.error_outline,
                text: bad.map(_problem).join('\n'),
              ),
            ],
            if (ok != null) ...[
              const SizedBox(height: 16),
              _results(ok),
            ],
          ],
        ),
      ),
    );
  }

  String _dnLabel(int dn) {
    if (_standard == FlangeStandard.en1092) return 'DN$dn';
    final spec = lookupFlangeJoint(_standard, dn, _rating);
    return spec == null ? 'DN$dn' : '${spec.npsLabel}  ·  DN$dn';
  }

  Widget _results(FlangeJointResult r) {
    final s = r.spec;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (r.notePl != null)
          QuoteNotice(
            adaptToDark: true,
            color: kWarn,
            icon: Icons.info_outline,
            text: _en ? (r.noteEn ?? r.notePl!) : r.notePl!,
          ),
        Wrap(
          spacing: 12,
          runSpacing: 12,
          children: [
            Readout(
              key: const ValueKey('fj-result-bolts'),
              label: context.tr(pl: 'Śruby', en: 'Bolts'),
              value: '${s.boltCount} × ${s.boltLabel}',
              hot: true,
            ),
            Readout(
              key: const ValueKey('fj-result-pcd'),
              label: context.tr(pl: 'Średnica podziałowa', en: 'Pitch diameter'),
              value: _n(s.pcdMm),
              unit: 'mm',
            ),
            Readout(
              key: const ValueKey('fj-result-hole'),
              label: context.tr(pl: 'Średnica otworów', en: 'Hole diameter'),
              value: _n(s.holeMm),
              unit: 'mm',
            ),
            Readout(
              key: const ValueKey('fj-result-od'),
              label: context.tr(pl: 'Średnica zewnętrzna', en: 'Outside diameter'),
              value: _n(s.odMm),
              unit: 'mm',
            ),
            Readout(
              key: const ValueKey('fj-result-length'),
              label: context.tr(
                  pl: 'Długość śruby / szpilki', en: 'Bolt / stud length'),
              value: r.orderLengthLabel,
              unit: context.tr(
                  pl: 'wymagane ${_n(r.requiredLengthMm)} mm',
                  en: 'required ${_n(r.requiredLengthMm)} mm'),
            ),
            Readout(
              key: const ValueKey('fj-result-wrench'),
              label: context.tr(pl: 'Klucz', en: 'Wrench'),
              value: r.wrenchLabel,
            ),
            Readout(
              key: const ValueKey('fj-result-torque'),
              label: context.tr(pl: 'Moment docelowy', en: 'Target torque'),
              value: r.torqueNm.toStringAsFixed(0),
              unit: 'N·m',
              hot: true,
            ),
          ],
        ),
        const SizedBox(height: 8),
        Text(
          context.tr(
            pl: 'Grubość jednego kołnierza ${_n(r.thicknessMm)} mm, uszczelka '
                '${_n(r.gasketMm)} mm, nakrętki ${r.nutCount} × ${_n(r.nut.heightMm)} mm. '
                'Długość w górę do typoszeregu.',
            en: 'One flange ${_n(r.thicknessMm)} mm, gasket ${_n(r.gasketMm)} mm, '
                'nuts ${r.nutCount} × ${_n(r.nut.heightMm)} mm. Length rounded up.',
          ),
          style: TextStyle(color: context.calcTextSec, height: 1.35),
        ),
        if (r.catalogStudLabel != null) ...[
          const SizedBox(height: 6),
          Text(
            context.tr(
              pl: 'Tabela B16.5 RF (uszczelka odniesienia): szpilka ${r.catalogStudLabel} '
                  '(${_n(r.catalogStudMm!)} mm). Przy innej uszczelce obowiązuje długość z wymiarów.',
              en: 'B16.5 RF table (reference gasket): stud ${r.catalogStudLabel} '
                  '(${_n(r.catalogStudMm!)} mm). A different gasket uses the dimensional length.',
            ),
            style: TextStyle(color: context.calcTextSec, height: 1.35),
          ),
        ],
        const SizedBox(height: 16),
        _section(context.tr(
            pl: 'Kolejność dokręcania — wzór krzyżowy',
            en: 'Tightening sequence — cross pattern')),
        Text(
          context.tr(
            pl: 'Numer 1 u góry, dalej zgodnie z ruchem wskazówek. '
                'Kolejność: ${r.crossOrder.join(' → ')}',
            en: 'Bolt 1 at the top, then clockwise. '
                'Order: ${r.crossOrder.join(' → ')}',
          ),
          key: const ValueKey('fj-sequence'),
          style: const TextStyle(height: 1.35),
        ),
        const SizedBox(height: 8),
        SizedBox(
          height: 220,
          child: CustomPaint(
            key: const ValueKey('fj-diagram'),
            painter: _FlangeStarPainter(
              boltCount: s.boltCount,
              order: r.crossOrder,
              color: kArc,
              textColor: kText,
            ),
          ),
        ),
        const SizedBox(height: 12),
        _section(context.tr(
            pl: 'Przejścia 30 / 60 / 100 %', en: 'Passes 30 / 60 / 100 %')),
        for (final p in r.passes)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Text(
              context.tr(
                pl: 'Przejście ${p.percent} % na krzyż: ${p.torqueNm.toStringAsFixed(0)} N·m',
                en: 'Pass ${p.percent} % crosswise: ${p.torqueNm.toStringAsFixed(0)} N·m',
              ),
              key: ValueKey('fj-pass-${p.percent}'),
            ),
          ),
        Text(
          context.tr(
            pl: 'Po 100 % przejdź okrężnie, aż nakrętki przestaną się obracać. '
                'To uproszczenie warsztatowe; procedura złącza może wymagać innych kroków.',
            en: 'After 100 %, go circular until the nuts stop turning. '
                'This is a workshop simplification; the joint procedure may require other steps.',
          ),
          style: TextStyle(color: context.calcTextMut, height: 1.35),
        ),
        const SizedBox(height: 16),
        FilledButton.icon(
          key: const ValueKey('fj-share'),
          style: FilledButton.styleFrom(
            minimumSize: const Size.fromHeight(52),
            backgroundColor: kArc,
            foregroundColor: kOnArc,
          ),
          onPressed: _sharing ? null : () => unawaited(_share(r)),
          icon: const Icon(Icons.share_outlined),
          label: Text(context.tr(pl: 'Udostępnij wynik', en: 'Share the result')),
        ),
        TextButton(
          key: const ValueKey('fj-copy'),
          onPressed: () => unawaited(copyToClipboard(
              context, flangeJointShareText(r, en: _en))),
          child: Text(context.tr(pl: 'Kopiuj wynik', en: 'Copy the result')),
        ),
      ],
    );
  }

  Widget _section(String text) => Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: Text(text,
            style: TextStyle(
                color: context.calcTextSec,
                fontWeight: FontWeight.w700,
                fontSize: 13)),
      );

  Widget _chip(String key, String label, bool selected, VoidCallback onTap) =>
      ChoiceChip(
        key: ValueKey(key),
        label: Text(label),
        selected: selected,
        onSelected: (_) => onTap(),
      );

  Widget _field({
    required String key,
    required TextEditingController controller,
    required String label,
    String? unit,
    String? error,
  }) =>
      FieldCaption(
        label: label,
        builder: (fieldLabel, _) => TextField(
          key: ValueKey(key),
          controller: controller,
          keyboardType: numberKeyboard(),
          inputFormatters: numberInputFormatters(),
          onChanged: (_) => setState(() {}),
          decoration: InputDecoration(
            labelText: fieldLabel,
            suffixText: unit,
            errorText: error,
            errorMaxLines: 3,
            isDense: true,
            border: const OutlineInputBorder(),
          ),
        ),
      );

  Widget _dropdown({
    required String key,
    required String label,
    required int value,
    required List<DropdownMenuItem<int>> items,
    required ValueChanged<int?> onChanged,
  }) =>
      FieldCaption(
        label: label,
        builder: (fieldLabel, _) => DropdownButtonFormField<int>(
          key: ValueKey('$key-$_standard-$_rating-$_dn'),
          initialValue: value,
          isExpanded: true,
          items: items,
          onChanged: onChanged,
          decoration: InputDecoration(
            labelText: fieldLabel,
            border: const OutlineInputBorder(),
          ),
        ),
      );
}

class _FlangeStarPainter extends CustomPainter {
  _FlangeStarPainter({
    required this.boltCount,
    required this.order,
    required this.color,
    required this.textColor,
  });

  final int boltCount;
  final List<int> order;
  final Color color;
  final Color textColor;

  @override
  void paint(Canvas canvas, Size size) {
    final c = Offset(size.width / 2, size.height / 2);
    final r = math.min(size.width, size.height) / 2 - 22;
    final ring = Paint()
      ..color = color.withValues(alpha: 0.35)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2;
    canvas.drawCircle(c, r, ring);
    canvas.drawCircle(c, r * 0.55, ring);

    Offset pos(int number) {
      final a = -math.pi / 2 + (number - 1) * 2 * math.pi / boltCount;
      return Offset(c.dx + r * math.cos(a), c.dy + r * math.sin(a));
    }

    final line = Paint()
      ..color = color.withValues(alpha: 0.55)
      ..strokeWidth = 1.4;
    for (var i = 0; i < order.length - 1; i++) {
      canvas.drawLine(pos(order[i]), pos(order[i + 1]), line);
    }

    final fill = Paint()..color = color;
    for (var n = 1; n <= boltCount; n++) {
      final p = pos(n);
      canvas.drawCircle(p, 11, fill);
      final tp = TextPainter(
        text: TextSpan(
          text: '$n',
          style: const TextStyle(
              color: Colors.white, fontSize: 11, fontWeight: FontWeight.w700),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(canvas, p - Offset(tp.width / 2, tp.height / 2));
    }
  }

  @override
  bool shouldRepaint(covariant _FlangeStarPainter old) =>
      old.boltCount != boltCount || old.order != order;
}
