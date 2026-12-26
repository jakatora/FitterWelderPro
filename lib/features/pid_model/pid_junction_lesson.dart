import 'package:flutter/material.dart';
import '../../i18n/app_language.dart';
import '../../widgets/account_session_popup.dart';

/// Synthetic examples only. This exercise cannot confirm a real connection.
class PidJunctionLessonButton extends StatelessWidget {
  const PidJunctionLessonButton({super.key});
  @override
  Widget build(BuildContext context) => TextButton.icon(
        key: const Key('pid-junction-lesson'),
        icon: const Icon(Icons.school_outlined),
        label: Text(context.tr(
            pl: 'Odgałęzienie czy skrzyżowanie?', en: 'Branch or crossing?')),
        onPressed: () => Navigator.push(context,
            ownerBoundPageRoute<void>(builder: (_) => const _Lesson())),
      );
}

enum _Answer { yes, no, unknown }

class _Lesson extends StatefulWidget {
  const _Lesson();
  @override
  State<_Lesson> createState() => _LessonState();
}

class _LessonState extends State<_Lesson> {
  _Answer example = _Answer.yes;
  _Answer? choice;
  final scroll = ScrollController();

  @override
  void dispose() {
    scroll.dispose();
    super.dispose();
  }

  void choose(_Answer answer) {
    setState(() => choice = answer);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && scroll.hasClients) {
        scroll.animateTo(scroll.position.maxScrollExtent,
            duration: const Duration(milliseconds: 200), curve: Curves.easeOut);
      }
    });
  }

  void next() {
    if (example == _Answer.unknown) {
      Navigator.pop(context);
      return;
    }
    setState(() {
      example = _Answer.values[example.index + 1];
      choice = null;
    });
    if (scroll.hasClients) scroll.jumpTo(0);
  }

  @override
  Widget build(BuildContext context) {
    String tr(String p, String e) => context.tr(pl: p, en: e);
    final theme = Theme.of(context), colors = theme.colorScheme;
    final correct = choice == example;
    final hint = switch (example) {
      _Answer.yes => correct
          ? tr(
              'Tak. Kropka łączy odgałęzienie B z rurą A–C. Kierunku przepływu tu nie pokazano.',
              'Yes. The dot connects branch B to pipe A–C. Flow direction is unknown.')
          : tr('Porównaj kropkę na linii A–C z legendą przykładu.',
              'Compare the dot on A–C with the example key.'),
      _Answer.no => correct
          ? tr(
              'Nie. A łączy się z C. Przerwa w pionowej linii oznacza tu skrzyżowanie bez połączenia.',
              'No. A connects to C. Here the vertical gap marks a crossing without a connection.')
          : tr('Co w tej legendzie oznacza przerwa w pionowej linii?',
              'What does the gap in the vertical line mean here?'),
      _Answer.unknown => correct
          ? tr(
              'Znak jest zasłonięty. Powiększ to miejsce na swoim rysunku i porównaj z legendą. Jeśli znak jest nieczytelny, poproś o lepszą kopię.',
              'Correct. The mark is hidden. Zoom in on your drawing and check its legend. If you still cannot see the mark, ask for a clearer copy.')
          : tr('Czy pod znakiem zapytania widać kropkę albo przerwę?',
              'The centre is hidden. Can you see a dot or a gap there?'),
    };
    final drawing = Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
              liveRegion: true,
              child: Text(
                  tr('Czy A i B są połączone?', 'Are A and B connected?'),
                  style: theme.textTheme.titleLarge)),
          const SizedBox(height: 10),
          DecoratedBox(
              decoration: BoxDecoration(
                  color: colors.surfaceContainerLow,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: colors.outlineVariant)),
              child: Padding(
                  padding:
                      const EdgeInsets.symmetric(vertical: 6, horizontal: 10),
                  child: Semantics(
                      excludeSemantics: true,
                      image: true,
                      label: switch (example) {
                        _Answer.yes => tr(
                            'Linia z B dochodzi do kropki na A–C.',
                            'The line from B meets a dot on A–C.'),
                        _Answer.no => tr('Przy linii A–C widać przerwę w B–D.',
                            'There is a gap in B–D at A–C.'),
                        _Answer.unknown => tr(
                            'Miejsce przecięcia A–C i B–D jest zasłonięte.',
                            'The intersection of A–C and B–D is obscured.'),
                      },
                      child: _Diagram(example, correct)))),
        ]);
    Widget keyRow(_Answer kind, String text) => Row(children: [
          CustomPaint(
              size: const Size(40, 32),
              painter: _Mark(kind, colors.onSurface, null, mini: true)),
          const SizedBox(width: 10),
          Expanded(child: Text(text, style: theme.textTheme.bodyMedium))
        ]);
    Widget controls(bool wide) => Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (!correct || wide) ...[
                Text(tr('Legenda tego przykładu', 'Key for this example'),
                    style: theme.textTheme.titleSmall),
                const SizedBox(height: 6),
                keyRow(
                    _Answer.yes, tr('Kropka · połączenie', 'Dot · connection')),
                const SizedBox(height: 4),
                keyRow(_Answer.no,
                    tr('Przerwa · bez połączenia', 'Gap · no connection')),
                const SizedBox(height: 12),
              ],
              if (!correct) ...[
                Row(children: [
                  for (final answer in [_Answer.yes, _Answer.no]) ...[
                    if (answer == _Answer.no) const SizedBox(width: 10),
                    Expanded(
                        child: OutlinedButton(
                            key: Key('junction-${answer.name}'),
                            onPressed: () => choose(answer),
                            child: Text(answer == _Answer.yes
                                ? tr('Tak', 'Yes')
                                : tr('Nie', 'No')))),
                  ]
                ]),
                const SizedBox(height: 6),
                OutlinedButton(
                    key: const Key('junction-unknown'),
                    onPressed: () => choose(_Answer.unknown),
                    child: Text(tr('Brak danych', 'Cannot tell'))),
              ],
              if (choice != null) ...[
                const SizedBox(height: 8),
                Semantics(
                    liveRegion: true,
                    child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Icon(
                              correct
                                  ? Icons.check_circle_outline
                                  : Icons.search,
                              color: colors.primary),
                          const SizedBox(width: 10),
                          Expanded(
                              child: Text(hint,
                                  key: Key(correct
                                      ? 'junction-right'
                                      : 'junction-retry'),
                                  style: theme.textTheme.bodyLarge)),
                        ])),
                if (correct) ...[
                  const SizedBox(height: 12),
                  FilledButton(
                      key: const Key('junction-next'),
                      onPressed: next,
                      child: Text(example == _Answer.unknown
                          ? tr('Wróć', 'Return')
                          : tr('Następny przykład', 'Next example')))
                ]
              ],
            ]);
    return Scaffold(
        appBar: AppBar(
            title: Text(
                tr('Przykład ${example.index + 1}/3',
                    'Example ${example.index + 1}/3'),
                style: theme.textTheme.titleMedium)),
        body: SafeArea(child: LayoutBuilder(builder: (context, bounds) {
          final wide = bounds.maxWidth >= 680;
          Widget panel(Widget content) => SingleChildScrollView(
              controller: scroll,
              padding: const EdgeInsets.all(16),
              child: content);
          if (wide) {
            return Center(
                child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 980),
                    child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                              child: SingleChildScrollView(
                                  primary: false,
                                  padding: const EdgeInsets.all(16),
                                  child: drawing)),
                          Expanded(child: panel(controls(true)))
                        ])));
          }
          return Align(
              alignment: Alignment.topCenter,
              child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 520),
                  child: panel(Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        drawing,
                        const SizedBox(height: 16),
                        controls(false)
                      ]))));
        })));
  }
}

class _Diagram extends StatelessWidget {
  const _Diagram(this.example, this.correct);
  final _Answer example;
  final bool correct;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context), colors = theme.colorScheme;
    final size = MediaQuery.textScalerOf(context).scale(18).clamp(18.0, 28.0);
    Widget label(String name, Alignment position) => Align(
        alignment: position,
        child: Text(name,
            style: theme.textTheme.titleMedium
                ?.copyWith(fontWeight: FontWeight.w700, fontSize: size),
            textScaler: TextScaler.noScaling));
    return SizedBox(
        height: 104 + size * 2,
        child: Stack(children: [
          Positioned.fill(
              left: size + 6,
              right: size + 6,
              top: size + 11,
              bottom: size + 11,
              child: CustomPaint(
                  painter: _Mark(example, colors.onSurface,
                      correct ? colors.primary : null))),
          label('A', Alignment.centerLeft),
          label('B', Alignment.topCenter),
          label('C', Alignment.centerRight),
          if (example != _Answer.yes) label('D', Alignment.bottomCenter),
          if (example == _Answer.unknown)
            Center(
                child: CircleAvatar(
                    radius: 22,
                    backgroundColor: colors.secondaryContainer,
                    foregroundColor: colors.onSecondaryContainer,
                    child: const Icon(Icons.question_mark))),
        ]));
  }
}

class _Mark extends CustomPainter {
  const _Mark(this.kind, this.ink, this.highlight, {this.mini = false});
  final _Answer kind;
  final Color ink;
  final Color? highlight;
  final bool mini;
  @override
  void paint(Canvas canvas, Size size) {
    final p = size.center(Offset.zero),
        a = Offset(0, p.dy),
        b = Offset(p.dx, 0),
        c = Offset(size.width, p.dy),
        d = Offset(p.dx, size.height);
    final brush = Paint()
      ..color = ink
      ..strokeWidth = mini ? 2 : 3;
    canvas.drawLine(a, c, brush);
    if (kind == _Answer.yes) {
      canvas.drawLine(b, p, brush);
      canvas.drawCircle(p, mini ? 4 : 7, brush);
    } else {
      final gap = Offset(0, mini ? 6 : 11);
      canvas.drawLine(b, p - gap, brush);
      canvas.drawLine(d, p + gap, brush);
    }
    if (highlight != null && kind != _Answer.unknown) {
      brush
        ..color = highlight!
        ..strokeWidth = 6;
      if (kind == _Answer.yes) {
        canvas.drawLine(a, p, brush);
        canvas.drawLine(p, b, brush);
        canvas.drawCircle(p, 7, brush);
      } else {
        canvas.drawLine(a, c, brush);
      }
    }
  }

  @override
  bool shouldRepaint(_Mark old) =>
      kind != old.kind ||
      ink != old.ink ||
      highlight != old.highlight ||
      mini != old.mini;
}
