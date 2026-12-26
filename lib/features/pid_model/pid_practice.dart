import 'package:flutter/material.dart';
import '../../i18n/app_language.dart';
import 'pid_junction_lesson.dart';
import '../../theme/app_theme.dart' show kWorkshopFontFamily;

class PidPracticeButton extends StatelessWidget {
  const PidPracticeButton({super.key});
  @override
  Widget build(BuildContext context) => TextButton.icon(
        key: const Key('pid-practice'),
        icon: const Icon(Icons.touch_app_outlined),
        label: Text(context.tr(
            pl: 'Przećwicz na przykładzie', en: 'Try a sample diagram')),
        onPressed: () => Navigator.of(context)
            .push(MaterialPageRoute<void>(builder: (_) => const _Practice())),
      );
}

/// A separate offline exercise. Nothing from this example is added to a sheet.
class _Practice extends StatefulWidget {
  const _Practice();
  @override
  State<_Practice> createState() => _PracticeState();
}

class _PracticeState extends State<_Practice> {
  int step = 0;
  bool? answer;
  final scroll = ScrollController();
  @override
  void dispose() {
    scroll.dispose();
    super.dispose();
  }

  void jump(int n) {
    setState(() {
      step = n;
      answer = null;
    });
    if (scroll.hasClients) scroll.jumpTo(0);
  }

  @override
  Widget build(BuildContext context) {
    String tr(String p, String e) => context.tr(pl: p, en: e);
    final theme = Theme.of(context), colors = theme.colorScheme;
    final items = <(String, String)>[
      (
        tr('T-01 · Zbiornik', 'T-01 · Tank'),
        tr('Tu zaczyna się nasz przykład. Z prawej strony zbiornika wychodzi rura. Znajdź pierwsze koło na tej rurze i dotknij go.',
            'Start here. A pipe leaves the right side of the tank. Find the first circle along that pipe and tap it.')
      ),
      (
        tr('P-01 · Pompa', 'P-01 · Pump'),
        tr('Pompa tłoczy wodę ze zbiornika. W tym przykładzie P przy symbolu pompy oznacza pompę. Samą literę P na innym schemacie sprawdź w jego legendzie.',
            'The pump moves water from the tank. Here P beside the pump identifies a pump. Check a lone P on another drawing against its legend.')
      ),
      (
        tr('V-01 · Zawór', 'V-01 · Valve'),
        tr('Dwa trójkąty stykające się wierzchołkami oznaczają tu zawór odcinający. Może zatrzymać przepływ. Z symbolu nie odczytasz, czy jest teraz otwarty.',
            'The two touching triangles represent a shut-off valve here. It can stop flow. The symbol does not tell you if it is open now.')
      ),
      (
        tr('PI-101 · wskaźnik ciśnienia', 'PI-101 · pressure indicator'),
        tr('Znajdź cienką linię między pompą a zaworem. P oznacza ciśnienie, I wskazanie, a 101 to numer pętli pomiarowej. To punkt pomiaru, nie druga pompa.',
            'Find the thin line between the pump and valve. P means pressure, I means indication and 101 identifies the instrument loop. This is a measurement point, not another pump.')
      ),
      (
        tr('Strzałka i DN 50', 'Arrow and DN 50'),
        tr('Grot wskazuje przepływ w prawo. Woda płynie od zbiornika przez pompę i zawór. DN 50 to rozmiar nominalny rury. Długości do cięcia szukaj na izometrii.',
            'The arrow points right. Water runs from the tank through the pump and valve. DN 50 is the nominal pipe size. Find cut lengths on the isometric.')
      ),
    ];
    final quiz = step == items.length;
    return Scaffold(
        appBar: AppBar(
            title: Text(tr('Jak czytać P&ID?', 'Reading a P&ID'),
                style: theme.textTheme.titleMedium)),
        body: SafeArea(
            child: SingleChildScrollView(
                controller: scroll,
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
                child: Center(
                    child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 580),
                        child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Text(
                                  tr('Przykład · obieg wody',
                                      'Example · water line'),
                                  style: theme.textTheme.labelLarge),
                              const SizedBox(height: 6),
                              _Scheme(
                                  active: quiz ? null : step,
                                  labels: [for (final i in items) i.$1],
                                  choose: jump),
                              const SizedBox(height: 8),
                              if (!quiz) ...[
                                Text(
                                    tr('Dotknij symbolu lub wybierz „Dalej”.',
                                        'Tap a symbol or choose Next.'),
                                    style: theme.textTheme.bodySmall),
                                const SizedBox(height: 14),
                                Row(children: [
                                  for (int i = 0; i < items.length; i++)
                                    Expanded(
                                        child: Container(
                                            height: 5,
                                            margin: const EdgeInsets.symmetric(
                                                horizontal: 2),
                                            decoration: BoxDecoration(
                                                borderRadius:
                                                    BorderRadius.circular(4),
                                                color: step == i
                                                    ? colors.primary
                                                    : colors.outlineVariant)))
                                ]),
                                const SizedBox(height: 14),
                                Semantics(
                                    liveRegion: true,
                                    child: Text(items[step].$1,
                                        style: theme.textTheme.titleLarge)),
                                const SizedBox(height: 8),
                                Text(items[step].$2,
                                    style: theme.textTheme.bodyLarge),
                                const SizedBox(height: 18),
                                Wrap(
                                    alignment: WrapAlignment.spaceBetween,
                                    spacing: 8,
                                    runSpacing: 8,
                                    children: [
                                      TextButton(
                                          onPressed: step == 0
                                              ? () => Navigator.pop(context)
                                              : () => jump(step - 1),
                                          child: Text(step == 0
                                              ? tr('Zamknij', 'Close')
                                              : tr('Wstecz', 'Back'))),
                                      FilledButton(
                                          key: const Key('pid-practice-next'),
                                          onPressed: () => jump(step + 1),
                                          child: Text(step == 4
                                              ? tr('Sprawdź się',
                                                  'Try a question')
                                              : tr('Dalej', 'Next'))),
                                    ])
                              ] else ...[
                                Text(
                                    tr('Gdzie mierzymy ciśnienie?',
                                        'Where is pressure measured?'),
                                    style: theme.textTheme.titleLarge),
                                const SizedBox(height: 12),
                                for (final right in [false, true])
                                  Padding(
                                      padding: const EdgeInsets.only(bottom: 8),
                                      child: OutlinedButton(
                                          key: Key(right
                                              ? 'pid-answer-right'
                                              : 'pid-answer-wrong'),
                                          onPressed: () =>
                                              setState(() => answer = right),
                                          child: Text(right
                                              ? tr('Między pompą a zaworem',
                                                  'Between the pump and valve')
                                              : tr('Przed pompą',
                                                  'Before the pump')))),
                                if (answer != null)
                                  Semantics(
                                      liveRegion: true,
                                      child: Text(
                                          answer!
                                              ? tr(
                                                  'Tak. Od PI-101 zejdź po cienkiej linii do kropki na rurze.',
                                                  'Correct. Follow the thin line from PI-101 to the dot on the pipe.')
                                              : tr(
                                                  'Spróbuj jeszcze raz. Znajdź PI i sprawdź, gdzie cienka linia dotyka rury.',
                                                  'Try again. Find PI and see where the thin line meets the pipe.'),
                                          key: Key(answer!
                                              ? 'pid-correct'
                                              : 'pid-retry'),
                                          style: theme.textTheme.titleSmall)),
                                const Divider(height: 28),
                                Text(tr(
                                    'Na własnym rysunku najpierw sprawdź numer arkusza, rewizję i legendę. Potem dotknij jednej rury. Samo skrzyżowanie linii nie dowodzi połączenia.',
                                    'On your drawing check the sheet number, revision and legend first. Then tap one pipe. Crossing lines alone do not prove a connection.')),
                                const SizedBox(height: 10),
                                const PidJunctionLessonButton(),
                                const SizedBox(height: 8),
                                FilledButton(
                                    key: const Key('pid-practice-finish'),
                                    onPressed: () => Navigator.pop(context),
                                    child: Text(tr(
                                        'Wróć do czytnika', 'Back to reader'))),
                              ],
                            ]))))));
  }
}

const _points = [
  Offset(38, 113),
  Offset(116, 113),
  Offset(215, 113),
  Offset(166, 41),
  Offset(285, 113)
];

class _Scheme extends StatelessWidget {
  const _Scheme(
      {required this.active, required this.labels, required this.choose});
  final int? active;
  final List<String> labels;
  final ValueChanged<int> choose;
  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return DecoratedBox(
        decoration: BoxDecoration(
            color: dark ? const Color(0xff142b34) : const Color(0xffedf5f5),
            borderRadius: BorderRadius.circular(14)),
        child: AspectRatio(
            aspectRatio: 320 / 178,
            child: LayoutBuilder(builder: (_, box) {
              final k = box.maxWidth / 320;
              return Stack(children: [
                Positioned.fill(
                    child: CustomPaint(painter: _SchemeArt(active, dark))),
                for (int i = 0; i < _points.length; i++)
                  Positioned(
                      left: _points[i].dx * k - 31 * k,
                      top: (_points[i].dy - 35) * k,
                      width: 62 * k,
                      height: 94 * k,
                      child: Semantics(
                          button: true,
                          label: labels[i],
                          selected: active == i,
                          child: GestureDetector(
                              key: Key('pid-symbol-$i'),
                              behavior: HitTestBehavior.opaque,
                              onTap: () => choose(i),
                              child: const SizedBox.expand()))),
              ]);
            })));
  }
}

class _SchemeArt extends CustomPainter {
  const _SchemeArt(this.active, this.dark);
  final int? active;
  final bool dark;
  @override
  void paint(Canvas c, Size s) {
    c.scale(s.width / 320);
    final ink = dark ? const Color(0xffecf8fa) : const Color(0xff173947);
    final hi = dark ? const Color(0xffffbe72) : const Color(0xff9a4300);
    final water = dark ? const Color(0xff63dfdf) : const Color(0xff006857);
    Paint pen(Color color, [double w = 2]) => Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = w
      ..strokeJoin = StrokeJoin.round;
    Color tone(int i) => i == active ? hi : ink;
    void label(String text, double x, double y, int i) {
      final tp = TextPainter(
          textDirection: TextDirection.ltr,
          text: TextSpan(
              text: text,
              style: TextStyle(
                  fontFamily: kWorkshopFontFamily,
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                  color: tone(i))))
        ..layout();
      tp.paint(c, Offset(x - tp.width / 2, y - tp.height / 2));
      tp.dispose();
    }

    if (active != null) {
      c.drawCircle(
          _points[active!], 31, Paint()..color = hi.withValues(alpha: .15));
    }
    final line = pen(water, 3);
    for (final (x, y) in [(62.0, 95.0), (137.0, 194.0), (236.0, 301.0)]) {
      c.drawLine(Offset(x, 113), Offset(y, 113), line);
    }
    c.drawRRect(
        RRect.fromRectAndRadius(
            const Rect.fromLTRB(14, 79, 62, 136), const Radius.circular(12)),
        pen(tone(0), 2.6));
    c.drawPath(
        Path()
          ..moveTo(15, 107)
          ..quadraticBezierTo(26, 99, 38, 107)
          ..quadraticBezierTo(50, 115, 61, 107),
        line);
    label('T-01', 38, 155, 0);
    c.drawCircle(_points[1], 21, pen(tone(1), 2.7));
    c.drawPath(
        Path()
          ..moveTo(106, 96)
          ..lineTo(135, 113)
          ..lineTo(106, 130)
          ..close(),
        pen(tone(1)));
    label('P-01', 116, 155, 1);
    c.drawPath(
        Path()
          ..moveTo(194, 100)
          ..lineTo(236, 126)
          ..lineTo(236, 100)
          ..lineTo(194, 126)
          ..close(),
        pen(tone(2), 2.6));
    label('V-01', 215, 155, 2);
    c.drawCircle(_points[3], 24, pen(tone(3)));
    c.drawLine(
        const Offset(166, 65), const Offset(166, 113), pen(tone(3), 1.6));
    c.drawCircle(const Offset(166, 113), 3.7, Paint()..color = tone(3));
    label('PI', 166, 33, 3);
    label('101', 166, 49, 3);
    c.drawPath(
        Path()
          ..moveTo(305, 113)
          ..lineTo(284, 103)
          ..lineTo(284, 123)
          ..close(),
        Paint()..color = active == 4 ? hi : water);
    label('DN 50', 282, 155, 4);
  }

  @override
  bool shouldRepaint(_SchemeArt old) =>
      active != old.active || dark != old.dark;
}
