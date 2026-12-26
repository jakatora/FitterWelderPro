import 'package:flutter/material.dart';
import '../domain/fitter/layout_geometry.dart';
import '../i18n/app_language.dart';
import '../widgets/layout_measurement_drawing.dart';
import '../widgets/number_field.dart';
import '../widgets/workshop_app_bar.dart';
import '../widgets/workspace_body.dart';

class LayoutTriangleScreen extends StatelessWidget {
  const LayoutTriangleScreen({super.key});
  @override
  Widget build(BuildContext context) => const _LayoutPage(flange: false);
}

class FlangeLayoutScreen extends StatelessWidget {
  const FlangeLayoutScreen({super.key});
  @override
  Widget build(BuildContext context) => const _LayoutPage(flange: true);
}

String _mm(double n) {
  if (n > 0 && n < .01) return '<0.01';
  return n.toStringAsFixed(2).replaceFirst(RegExp(r'\.?0+$'), '');
}

String _deg(double n) => n > 89.9995 && n < 90
    ? '<90'
    : n > 0 && n < .001
        ? '<0.001'
        : n.toStringAsFixed(3).replaceFirst(RegExp(r'\.?0+$'), '');

class _LayoutPage extends StatefulWidget {
  const _LayoutPage({required this.flange});
  final bool flange;
  @override
  State<_LayoutPage> createState() => _LayoutPageState();
}

class _LayoutPageState extends State<_LayoutPage> {
  TriangleInputs mode = TriangleInputs.legs;
  bool fromChord = false;
  final fields = [TextEditingController(), TextEditingController()];
  final focus = [FocusNode(), FocusNode()];
  bool get flange => widget.flange;
  String tr(String pl, String en) => context.tr(pl: pl, en: en);

  List<String> symbols(TriangleInputs value) => switch (value) {
        TriangleInputs.legs => ['A', 'B'],
        TriangleInputs.riseAngle => ['B', 'α'],
        TriangleInputs.riseDiagonal => ['B', 'C'],
        TriangleInputs.baseAngle => ['A', 'α'],
        TriangleInputs.diagonalAngle => ['C', 'α'],
        TriangleInputs.baseDiagonal => ['A', 'C'],
      };
  List<String> get keys =>
      flange ? [fromChord ? 'S' : 'PCD', 'n'] : symbols(mode);
  String name(String key) => switch (key) {
        'A' => tr('Rzut poziomy', 'Horizontal run'),
        'B' => tr('Wznios', 'Rise'),
        'C' => tr('Przekątna', 'Diagonal'),
        'α' => tr('Kąt od poziomu', 'Angle from horizontal'),
        'PCD' => tr('Średnica podziałowa', 'Bolt circle diameter'),
        'n' => tr('Liczba otworów', 'Hole count'),
        'S' => tr('Rozstaw osi otworów', 'Hole centre spacing'),
        'Y' => tr('Wysokość nad osią', 'Height above centre'),
        _ => tr('Kąt między otworami', 'Hole pitch angle')
      };

  @override
  void initState() {
    super.initState();
    for (final f in focus) {
      f.addListener(_refresh);
    }
  }

  void _refresh() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    for (final f in focus) {
      f.removeListener(_refresh);
      f.dispose();
    }
    for (final c in fields) {
      c.dispose();
    }
    super.dispose();
  }

  void _switch(TriangleInputs next) {
    if (mode == next) return;
    final previous = {for (int i = 0; i < 2; i++) keys[i]: fields[i].text};
    FocusScope.of(context).unfocus();
    setState(() {
      mode = next;
      for (int i = 0; i < 2; i++) {
        fields[i].text = previous[keys[i]] ?? '';
      }
    });
  }

  void fill(bool example) {
    FocusScope.of(context).unfocus();
    final values = flange
        ? fromChord
            ? ['100', '6']
            : ['200', '8']
        : switch (mode) {
            TriangleInputs.legs => ['400', '300'],
            TriangleInputs.riseDiagonal => ['300', '500'],
            TriangleInputs.riseAngle => ['300', '30'],
            TriangleInputs.baseAngle => ['400', '30'],
            TriangleInputs.diagonalAngle => ['500', '30'],
            TriangleInputs.baseDiagonal => ['400', '500'],
          };
    setState(() {
      for (int i = 0; i < 2; i++) {
        fields[i].text = example ? values[i] : '';
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context), colors = theme.colorScheme;
    final errors = <String?>[null, null];
    final numbers = <double>[0, 0];
    for (int i = 0; i < 2; i++) {
      final value = fields[i].text.trim();
      if (value.isEmpty) continue;
      final n = parseDecimal(value);
      if (keys[i] == 'n') {
        final count = int.tryParse(value);
        if (count == null || count < 3 || count > 200) {
          errors[i] = tr('Wpisz od 3 do 200 otworów', 'Enter 3 to 200 holes');
        }
      } else if (keys[i] == 'α') {
        if (n == null || n <= 0 || n >= 90) {
          errors[i] = tr('Kąt musi być większy od 0° i mniejszy od 90°',
              'Angle must be above 0° and below 90°');
        }
      } else if (n == null || n <= 0 || n > 1000000) {
        errors[i] = tr('Podaj dodatni wymiar do 1 000 000 mm',
            'Enter a positive length up to 1,000,000 mm');
      }
      numbers[i] = n ?? 0;
    }
    if (!flange &&
        keys[1] == 'C' &&
        numbers[1] > 0 &&
        numbers[1] <= numbers[0]) {
      errors[1] = tr('Przekątna C musi być dłuższa od ${keys.first}',
          'Diagonal C must be longer than ${keys.first}');
    }
    final ready = errors.every((v) => v == null) && numbers.every((v) => v > 0);
    final triangle =
        !flange && ready ? layoutTriangle(mode, numbers[0], numbers[1]) : null;
    final holes = flange && ready
        ? twoHoleLayout(numbers[0], numbers[1].toInt(), fromChord: fromChord)
        : null;
    final outputs = <String, String>{
      if (triangle != null) ...{
        'C': '${_mm(triangle.diagonal)} mm',
        'A': '${_mm(triangle.base)} mm',
        'B': '${_mm(triangle.rise)} mm',
        'α': '${_deg(triangle.angle)}°',
      },
      if (holes != null) ...{
        'PCD': '${_mm(holes.pcd)} mm',
        'S': '${_mm(holes.chord)} mm',
        'Y': '${_mm(holes.height)} mm',
        'β': '${_deg(holes.pitch)}°',
      },
    }..removeWhere((id, _) => keys.contains(id));
    final active = focus[0].hasFocus
        ? keys[0]
        : focus[1].hasFocus
            ? keys[1]
            : '';
    final description = flange
        ? tr(
            'PCD przebiega przez środki otworów. S mierz w linii prostej między środkami dwóch sąsiednich otworów. Y mierz od poziomej osi kołnierza.',
            'PCD runs through the hole centres. Measure S straight between neighbouring centres and Y up from the horizontal flange axis.')
        : tr(
            'A mierz w poziomie, B w pionie. C łączy końce, a kąt α mierz od A do C.',
            'Measure A horizontally and B vertically. C joins the ends. Measure α from A to C.');
    final figure = Column(children: [
      LayoutMeasurementDrawing(
          description: description,
          active: active,
          triangle: flange
              ? null
              : triangle ?? layoutTriangle(TriangleInputs.legs, 400, 300),
          holes: flange
              ? holes ??
                  twoHoleLayout(
                      200,
                      errors[1] == null && numbers[1] > 0
                          ? numbers[1].toInt()
                          : 8)
              : null),
      const SizedBox(height: 6),
      Text(tr('Schemat poglądowy', 'Schematic view'),
          style: theme.textTheme.bodySmall)
    ]);
    Widget input(int i) {
      final id = keys[i];
      final decimal = id != 'n';
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text('$id · ${name(id)}', style: theme.textTheme.titleSmall),
        const SizedBox(height: 5),
        TextField(
            key: Key('layout-input-$id'),
            controller: fields[i],
            focusNode: focus[i],
            keyboardType: numberKeyboard(decimal: decimal),
            inputFormatters: numberInputFormatters(decimal: decimal),
            textInputAction:
                i == 0 ? TextInputAction.next : TextInputAction.done,
            onChanged: (_) => _refresh(),
            decoration: InputDecoration(
                hintText: '—',
                suffixText: id == 'α'
                    ? '°'
                    : decimal
                        ? 'mm'
                        : null,
                errorText: errors[i],
                errorMaxLines: 4,
                border: const OutlineInputBorder())),
      ]);
    }

    final form =
        Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Text(tr('Które wymiary znasz?', 'Which dimensions do you know?'),
          style: theme.textTheme.titleSmall),
      const SizedBox(height: 4),
      if (flange)
        Wrap(spacing: 6, runSpacing: 4, children: [
          for (final chord in [false, true])
            ChoiceChip(
                key: Key(chord ? 'layout-mode-chord' : 'layout-mode-pcd'),
                label: Text(chord ? 'S + n' : 'PCD + n'),
                selected: fromChord == chord,
                showCheckmark: false,
                onSelected: (_) {
                  if (chord == fromChord) return;
                  FocusScope.of(context).unfocus();
                  setState(() {
                    fromChord = chord;
                    fields[0].clear();
                  });
                })
        ])
      else
        for (final group in const [
          [
            TriangleInputs.legs,
            TriangleInputs.baseDiagonal,
            TriangleInputs.riseDiagonal
          ],
          [
            TriangleInputs.baseAngle,
            TriangleInputs.riseAngle,
            TriangleInputs.diagonalAngle
          ]
        ])
          Wrap(spacing: 6, runSpacing: 4, children: [
            for (final option in group)
              ChoiceChip(
                  key: Key('layout-mode-${option.name}'),
                  label: Text(symbols(option).join(' + ')),
                  selected: option == mode,
                  showCheckmark: false,
                  onSelected: (_) => _switch(option)),
          ]),
      const SizedBox(height: 12),
      LayoutBuilder(
          builder: (context, c) => c.maxWidth >= 350 &&
                  MediaQuery.textScalerOf(context).scale(14) <= 17
              ? Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
                  Expanded(child: input(0)),
                  const SizedBox(width: 12),
                  Expanded(child: input(1))
                ])
              : Column(
                  children: [input(0), const SizedBox(height: 12), input(1)])),
      const SizedBox(height: 8),
      Wrap(alignment: WrapAlignment.spaceBetween, children: [
        TextButton.icon(
            key: const Key('layout-example'),
            onPressed: () => fill(true),
            icon: const Icon(Icons.lightbulb_outline),
            label: Text(tr('Wstaw przykład', 'Load example'))),
        TextButton(
            key: const Key('layout-clear'),
            onPressed: () => fill(false),
            child: Text(tr('Wyczyść', 'Clear'))),
      ]),
      if (outputs.isNotEmpty)
        Container(
            key: const Key('layout-result'),
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
                color: colors.primaryContainer,
                borderRadius: BorderRadius.circular(14)),
            child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final e in outputs.entries) ...[
                    if (e.key != outputs.keys.first) const SizedBox(height: 10),
                    Text(
                        e.key == 'β'
                            ? name(e.key)
                            : '${e.key} · ${name(e.key)}',
                        style: theme.textTheme.labelLarge
                            ?.copyWith(color: colors.onPrimaryContainer)),
                    SelectableText(e.value,
                        style: theme.textTheme.titleLarge?.copyWith(
                            fontWeight: FontWeight.bold,
                            color: colors.onPrimaryContainer)),
                  ],
                  if (holes != null)
                    Text(
                        tr('Po ${_deg(holes.pitch / 2)}° z każdej strony pionu',
                            '${_deg(holes.pitch / 2)}° either side of vertical'),
                        style: theme.textTheme.bodyMedium
                            ?.copyWith(color: colors.onPrimaryContainer)),
                ])),
      const SizedBox(height: 12),
      Text(description),
      const SizedBox(height: 8),
      Text(
          flange
              ? tr(
                  'Dla otworów rozmieszczonych równomiernie i symetrycznie względem pionu. Sprawdź orientację na rysunku projektu.',
                  'For equally spaced holes straddling the vertical axis. Check orientation on the project drawing.')
              : tr(
                  'C to odległość między punktami. Przed cięciem uwzględnij odjęcia za kształtki i szczeliny.',
                  'C measures point to point. Account for fittings and weld gaps before cutting.'),
          style: theme.textTheme.bodyMedium
              ?.copyWith(fontWeight: FontWeight.w600)),
    ]);
    return Scaffold(
        appBar: workshopAppBar(context,
            feedbackId: flange ? 'flange_layout' : 'layout_triangle',
            title: Text(flange
                ? tr('Rozstaw otworów kołnierza', 'Flange hole spacing')
                : tr('Trójkąt monterski', 'Right triangle'))),
        body: SafeArea(
            child: WorkspaceBody(
                maxWidth: 980,
                child: SingleChildScrollView(
                  keyboardDismissBehavior:
                      ScrollViewKeyboardDismissBehavior.onDrag,
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 36),
                  child: LayoutBuilder(
                      builder: (context, c) => c.maxWidth >= 680
                          ? Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                  Expanded(child: figure),
                                  const SizedBox(width: 24),
                                  Expanded(child: form)
                                ])
                          : Column(children: [
                              ConstrainedBox(
                                  constraints:
                                      const BoxConstraints(maxWidth: 440),
                                  child: figure),
                              const SizedBox(height: 12),
                              form
                            ])),
                ))));
  }
}
