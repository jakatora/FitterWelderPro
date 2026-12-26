import 'dart:math' as math;
import 'dart:ui' show ClipOp;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../domain/iso3d/scan_pipe_scene.dart';
import '../i18n/app_language.dart';
import '../services/iso_dimension_dots.dart' show IsoDotLine;
import '../services/local_iso_dimensions.dart';
import '../services/local_iso_offset.dart';
import '../services/scan_to_project.dart' show planFromScan;
import '../widgets/account_session_popup.dart';
import '../widgets/iso3d_preview.dart';
import '../widgets/iso_reference_photo.dart';
import '../widgets/iso_print_detail.dart';
import '../widgets/number_field.dart'
    show numberInputFormatters, numberKeyboard;
import '../widgets/workshop_app_bar.dart';

class LocalIsoOffsetScreen extends StatefulWidget {
  const LocalIsoOffsetScreen(
      {super.key,
      required this.route,
      required this.photo,
      required this.drawing,
      required this.sheet,
      required this.revision,
      this.gapMm = 0,
      this.initialDn});
  final LocalIsoRoute route;
  final IsoReferencePhoto photo;
  final int? initialDn;
  final double gapMm;
  final String drawing, sheet, revision;
  @override
  State<LocalIsoOffsetScreen> createState() => _OffsetState();
}

class _OffsetState extends State<LocalIsoOffsetScreen> {
  LocalIsoRoute get route => widget.route;
  LocalIsoChain? get chain =>
      route is LocalIsoChain ? route as LocalIsoChain : null;
  LocalIsoOffset? get offset =>
      route is LocalIsoOffset ? route as LocalIsoOffset : null;
  LocalIsoTee? get tee => route is LocalIsoTee ? route as LocalIsoTee : null;
  late final outlet = TextEditingController(text: tee?.outletDn?.toString());
  bool get straight => chain != null;
  bool get projection => !straight && !first && !last;
  int get corners => route.pipes.length - 1;
  bool get fragment => chain?.fragment == true;
  late String? start = chain?.startPort, end = chain?.endPort;
  bool elbow(String? port) => port != null && port != LocalIsoChain.open;
  int get fittings => tee != null ? 1 + tee!.bends : corners + (elbow(start) ? 1 : 0) + (elbow(end) ? 1 : 0);
  int number(int run) => chain?.numbers[run] ?? run + 1;
  String tr(String pl, String en) => context.tr(pl: pl, en: en);
  int index = 0, flips = 0;
  bool agreed = false, busy = false;
  String? error;
  bool nearValue = false;
  final warning = GlobalKey();
  final scroll = ScrollController();
  late final dn = TextEditingController(text: widget.initialDn?.toString());
  late final values = [
    for (final n in [
      if (straight)
        for (final p in route.prints) p.readings.singleOrNull
      else ...[
        route.prints.first.readings.singleOrNull,
        ...route.prints[1].witness.legs.map((l) => l.mm),
        route.prints.last.readings.singleOrNull,
      ],
    ])
      TextEditingController(text: n == null ? '' : localIsoNumber(n))
  ];
  late final directions =
      List<String?>.filled(offset?.arrows.length ?? route.pipes.length, null);
  bool get first => index == 0;
  bool get last => index == values.length - 1;
  int get leg => straight
      ? index
      : first || last
          ? offset!.along
          : index - 1;
  bool get choose => straight
      ? chain!.references[index] == index + 1
      : first || (!last && leg != offset!.along);
  @override
  void dispose() {
    for (final c in [dn, outlet, ...values]) {
      c.dispose();
    }
    scroll.dispose();
    super.dispose();
  }

  String axis(String v) => switch (v) {
        'E' => tr('Wschód', 'East'),
        'W' => tr('Zachód', 'West'),
        'N' => tr('Północ', 'North'),
        'S' => tr('Południe', 'South'),
        'UP' => tr('Góra', 'Up'),
        _ => tr('Dół', 'Down'),
      };

  void move(int next) {
    FocusScope.of(context).unfocus();
    if (scroll.hasClients) scroll.jumpTo(0);
    setState(() {
      index = next;
      flips = 0;
      if (chain case final path? when !choose) {
        directions[index] = path.repeated(index, directions);
      }
      error = null;
      agreed = false;
    });
  }

  void pick(String value) {
    FocusScope.of(context).unfocus();
    setState(() {
      if (directions[leg] != value) {
        if (elbow(end)) end = '';
        if (first && elbow(start)) start = '';
        agreed = false;
        // A changed upstream axis invalidates any downstream assignment.
        for (int i = 0; i < directions.length; i++) {
          if (first || (i > leg && i != offset?.along)) directions[i] = null;
        }
      }
      directions[leg] = value;
      error = null;
    });
  }

  bool allowed(String value) {
    if (chain case final path?) return path.accepts(index, value, directions);
    if (first) return true;
    for (final (i, axis) in directions.indexed) {
      if (axis != null &&
          (i == offset?.along || i < leg) &&
          !LocalIsoRoute.independent(axis, value)) {
        return false;
      }
    }
    return true;
  }

  void fail(String text, {bool atValue = false}) {
    setState(() {
      error = text;
      nearValue = atValue;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !scroll.hasClients || error != text) return;
      if (!atValue) {
        scroll.jumpTo(scroll.position.maxScrollExtent);
        return;
      }
      // Keep the full drawing and the field in sight when there is room.
      // A keyboard or large print may still require a small scroll.
      scroll.jumpTo(0);
      final ctx = warning.currentContext;
      if (ctx != null) {
        Scrollable.ensureVisible(ctx,
            alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd);
      }
    });
  }

  void _changed(String value) {
    if (error != null || agreed || tee != null) {
      setState(() {
        error = null;
        agreed = false;
      });
    }
  }

  Widget? _teePreview(ThemeData theme) {
    final fork = tee;
    final size = int.tryParse(dn.text);
    final iso = localIsoMm(values[index].text);
    if (fork == null || fork.bends == 0 || size == null || iso == null) {
      return null;
    }
    final side = int.tryParse(outlet.text) ?? 0;
    final ends = fork.withOutlet(side).deductions(size, index);
    if (ends == null || ends.isEmpty) return null;
    final allowance = ends.length * widget.gapMm;
    final remaining = iso - ends.fold<int>(0, (sum, mm) => sum + mm) - allowance;
    if (remaining <= 0) return null;
    final terms = [
      localIsoNumber(iso),
      ...ends.map((v) => v.toString()),
      if (allowance > 0) '(${ends.length} × ${localIsoNumber(widget.gapMm)})',
    ];
    final bore = index >= fork.outlet ? side : size;
    final colors = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(allowance > 0
              ? tr('Podgląd ze szczelinami · DN$bore', 'Preview with weld gaps · DN$bore')
              : tr('Podgląd bez szczelin · DN$bore', 'Preview before weld gaps · DN$bore'),
              style: theme.textTheme.bodySmall?.copyWith(color: colors.onSurfaceVariant)),
          Text('${terms.join(" − ")} = ${localIsoNumber(remaining)} mm',
              key: const Key('tee-preview-mm'),
              style: theme.textTheme.titleMedium?.copyWith(
                  color: colors.primary, fontWeight: FontWeight.w700)),
        ],
      ),
    );
  }

  bool fits(int run, double length) {
    final terminal = run == 0 && elbow(start) || run == corners && elbow(end);
    final allowance = widget.gapMm * route.welds(run, terminalElbow: terminal);
    bool enough(int reach) {
      if (length > reach + allowance) return true;
      final total = localIsoNumber(reach + allowance);
      fail(tr('Kształtki i szczeliny zajmują $total mm. Sprawdź wymiar i DN.',
          'Fittings and weld gaps use $total mm. Check the length and DN.'),
          atValue: true);
      return false;
    }

    if (tee case final fork?) {
      final main = int.parse(dn.text);
      final side = int.tryParse(outlet.text) ?? 0;
      final reach = fork.withOutlet(side).elbowSpaceMm(main, run);
      if (reach == null || length <= reach) {
        fail(reach == null
            ? tr('Sprawdź DN. Brak wymiaru kształtki w tabeli.',
                'Check DN. No matching fitting in the table.')
            : tr('Kształtki zajmują $reach mm. Sprawdź długość rury.',
                'Fittings take up $reach mm. Check pipe length.'), atValue: true);
        return false;
      }
      return enough(reach);
    }
    final used =
        route.elbowSpaceMm(int.parse(dn.text), run, terminalElbow: terminal);
    if (used == null) return true;
    if (length > used) return enough(used);
    final angle = straight ? 90 : 45;
    final mm = localIsoNumber(length);
    final pair = terminal || run > 0 && run < corners;
    final part = pair ? tr('Dwa kolana', 'Two elbows') : tr('Kolano', 'Elbow');
    final spec = '$part $angle° LR DN${dn.text}';
    fail(
        tr('Wymiar ISO rury nr ${number(run)} to $mm mm. $spec – $used mm bez szczelin. Brak miejsca na prostą rurę. Sprawdź wymiar i DN.',
            'ISO length of pipe ${number(run)} is $mm mm. $spec – $used mm before gaps. No pipe length remains. Check the dimension and DN.'),
        atValue: true);
    return false;
  }

  Future<void> next() async {
    if (busy) return;
    FocusScope.of(context).unfocus();
    if (!RegExp(r'^[1-9][0-9]{0,3}$').hasMatch(dn.text)) {
      return fail(tr('Wpisz DN z rysunku.', 'Enter the drawing DN.'),
          atValue: true);
    }
    if (tee?.outlet == index &&
        !RegExp(r'^[1-9][0-9]{0,3}$').hasMatch(outlet.text)) {
      return fail(tr('Wpisz DN odejścia.', 'Enter outlet DN.'), atValue: true);
    }
    final entered = localIsoMm(values[index].text);
    if (entered == null) {
      final empty = !projection && values[index].text.trim().isEmpty;
      final print = empty ? route.prints[last ? corners : index] : null;
      if ((print?.readings.length ?? 0) > 1) {
        return fail(
            tr('Wybierz odczyt lub wpisz inną wartość.',
                'Choose a reading or enter a different value.'),
            atValue: true);
      }
      final missing = print?.witness.unread == true;
      return fail(
          missing
              ? tr('Wpisz wymiar między zielonymi punktami.',
                  'Enter the drawing dimension between the green points.')
              : tr('Sprawdź wymiar w mm.', 'Check the dimension in mm.'),
          atValue: true);
    }
    if (!projection && !fits(last ? corners : index, entered)) return;
    if (directions[leg] == null) {
      return fail(
          tr('Wskaż kierunek strzałki.', 'Choose the arrow direction.'));
    }
    if (straight && tee == null && (first || last)) {
      final port = first ? start : end;
      if (port == null) {
        return fail(first
            ? tr('Wskaż początek wymiaru.', 'Choose where the dimension starts.')
            : tr('Wskaż koniec wymiaru.', 'Choose where the dimension ends.'));
      }
      if (elbow(port) && !LocalIsoRoute.independent(directions[leg]!, port)) {
        return fail(tr('Wybierz kierunek wolnego króćca kolana.',
            'Choose the direction of the free elbow port.'));
      }
    }
    if (offset case final route? when index == values.length - 2) {
      final legs = [
        for (final c in values.skip(1).take(route.arrows.length))
          localIsoMm(c.text)!,
      ];
      final mismatch = route.mismatch(legs);
      if (mismatch != null) {
        final run = localIsoNumber(mismatch.run);
        final rise = localIsoNumber(mismatch.rise);
        final angle = mismatch.degrees
            .toStringAsFixed((mismatch.degrees - 45).abs() < .001 ? 7 : 3);
        return fail(
            tr('Wzdłuż rury $run mm, w poprzek $rise mm. Kąt $angle° nie pasuje do kolan 45°. Sprawdź rzuty. Jeśli rysunek podaje wartości zaokrąglone, wróć do osobnych odcinków.',
                'Along the pipe $run mm, across $rise mm. The $angle° angle does not match 45° elbows. Check the legs. For rounded values, return to separate runs.'),
            atValue: true);
      }
      final length = route.withLegs(legs)?.total;
      if (length == null) {
        return fail(
            tr('Sprawdź długości rzutów.', 'Check the projection lengths.'),
            atValue: true);
      }
      if (!fits(1, length)) return;
    }
    if (!last) {
      move(index + 1);
      return;
    }
    if (!agreed) {
      return fail(tee != null
          ? tr('Potwierdź trójnik i końce rur.', 'Confirm tee and pipe ends.')
          : straight
          ? tr('Potwierdź kolana i końce trasy.',
              'Confirm the elbows and pipe ends.')
          : tr('Potwierdź oba kolana i końce rur.',
              'Confirm both elbows and the pipe ends.'));
    }
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final hash = await widget.photo.fingerprint;
      if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
      final selected = tee?.withOutlet(int.parse(outlet.text)) ??
          chain?.withEnds(start, end) ?? route;
      final scan = selected.draft(
          lengths: values.map((c) => localIsoMm(c.text)!).toList(),
          directions: directions.cast<String>(),
          confirmedBw: agreed,
          gapMm: widget.gapMm,
          dn: int.parse(dn.text),
          hash: hash,
          drawing: widget.drawing,
          sheet: widget.sheet,
          revision: widget.revision);
      if (scan == null) {
        return fail(tr('Sprawdź wymiary, kierunki i oznaczenia rysunku.',
            'Check the dimensions, directions and drawing references.'));
      }
      final scene = buildScanPipeScene(scan,
          plan: fragment ? planFromScan(scan) : null,
          allowedCuts: const {},
          english: tr('pl', 'en') == 'en',
          title: straight ? tr('Trasa', 'Route') : tr('Etaż', 'Offset'));
      if (scene.runs.length != route.pipes.length ||
          scene.fittings.length != fittings ||
          scene.directionWarnings.isNotEmpty ||
          scene.elbowIssues.isNotEmpty) {
        if (tee != null) {
          return fail(tr('Sprawdź przelot, odejście i DN trójnika.',
              'Check the tee run, outlet and DN.'));
        }
        return fail(tr('Sprawdź kierunki i wymiary kolan.',
            'Check the directions and elbow dimensions.'));
      }
      final save = await Navigator.of(context).push(ownerBoundPageRoute<bool>(
          builder: (ctx) => Scaffold(
              appBar: workshopAppBar(ctx,
                  title: Text(straight
                      ? tr('Trasa 3D', '3D route')
                      : tr('Etaż 3D', '3D offset'))),
              body: SafeArea(
                  child: Column(children: [
                Expanded(
                    child: Iso3dPreview(
                        key: const Key('offset-preview'),
                        scene: scene,
                        isoOnly: true)),
                Padding(
                    padding: const EdgeInsets.fromLTRB(12, 6, 12, 10),
                    child: SizedBox(
                        width: double.infinity,
                        child: FilledButton.icon(
                            key: const Key('offset-save'),
                            onPressed: () => Navigator.pop(ctx, true),
                            icon: const Icon(Icons.check),
                            label: Text(tr('Zapisz trasę ze zdjęciem',
                                'Save route with photo')))))
              ])))));
      if (mounted &&
          save == true &&
          ModalRoute.of(context)?.isCurrent == true) {
        Navigator.pop(context, scan);
      }
    } catch (_) {
      if (mounted) {
        fail(tr('Nie udało się przygotować trasy. Sprawdź zdjęcie i wymiary.',
            'Could not prepare route. Check the photo and dimensions.'));
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Widget _choices(List<double> readings) {
    final field = values[index];
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      const SizedBox(height: 8),
      Text(readings.length == 2
          ? tr('Porównaj podkreślone cyfry ze zdjęciem.',
              'Compare the underlined digits with the photo.')
          : tr('Porównaj ze zdjęciem lub wpisz inną wartość.',
              'Compare with the photo or type a different value.')),
      ValueListenableBuilder<TextEditingValue>(
          valueListenable: field,
          builder: (context, value, _) {
            final selected = localIsoMm(value.text);
            return Wrap(spacing: 8, children: [
              for (final (i, mm) in readings.indexed)
                ChoiceChip(
                    key: ValueKey('iso-candidate-${localIsoNumber(mm)}'),
                    selected: selected == mm,
                    showCheckmark: readings.length == 2,
                    label: readings.length == 2
                        ? isoReadingLabel(context, localIsoNumber(mm),
                            localIsoNumber(readings[1 - i]))
                        : Text('${localIsoNumber(mm)} mm'),
                    onSelected: (pick) {
                      if (!pick) return;
                      FocusScope.of(context).unfocus();
                      field.text = localIsoNumber(mm);
                      _changed(field.text);
                    })
            ]);
          })
    ]);
  }

  Widget _endChoice(String ray) {
    final atStart = first;
    final value = atStart ? start : end;
    void change(String port) {
      FocusScope.of(context).unfocus();
      setState(() {
        if (atStart) {
          start = port;
        } else {
          end = port;
        }
        error = null;
        agreed = false;
      });
    }

    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(
            atStart
                ? tr('Początek wymiaru', 'Start of dimension')
                : tr('Koniec wymiaru', 'End of dimension'),
            style: Theme.of(context).textTheme.titleMedium),
        Wrap(spacing: 8, runSpacing: 2, children: [
          ChoiceChip(
              key: const Key('port-open'),
              label: Text(tr('Czoło rury', 'Pipe face')),
              selected: value == LocalIsoChain.open,
              onSelected: (_) => change(LocalIsoChain.open)),
          ChoiceChip(
              key: const Key('port-elbow'),
              label: Text(tr('Oś kolana 90°', '90° elbow centre')),
              selected: elbow(value),
              onSelected: (_) {
                if (!elbow(value)) change('');
              }),
        ]),
        if (elbow(value)) ...[
          const SizedBox(height: 6),
          Text(tr('W którą stronę wychodzi wolny króciec?',
              'Which way does the free port point?')),
          Wrap(spacing: 8, runSpacing: 2, children: [
            for (final code in LocalIsoRoute.axes)
              if (LocalIsoRoute.independent(ray, code))
                ChoiceChip(
                    key: ValueKey('port-axis-$code'),
                    label: Text(axis(code)),
                    selected: value == code,
                    onSelected: (_) => change(code))
          ]),
        ]
      ]),
    );
  }

  String endName(String? port) => switch (port) {
        LocalIsoChain.open => tr('czoło rury', 'pipe face'),
        null || '' => tr('do wyboru', 'choose end'),
        _ => tr('kolano · ${axis(port)}', 'elbow · ${axis(port)}'),
      };

  Widget _detail(Rect box, IsoDotLine span, {required bool compare}) {
    final original = widget.photo.size;
    Offset pixel(Offset p) =>
        Offset(p.dx * original.width, p.dy * original.height);
    final crop =
        Rect.fromPoints(pixel(box.topLeft), pixel(box.bottomRight)).inflate(5);
    final d = pixel(span.b) - pixel(span.a);
    final vertical = d.dy.abs() > d.dx.abs();
    final oriented = vertical ? (d.dy < 0 ? d : -d) : (d.dx > 0 ? d : -d);
    final matches = vertical == (crop.height > crop.width);
    final length = crop.size.longestSide;
    // A word box from another OCR pass may still be horizontal on a
    // vertical witness. Keep the two outside digits in view either way.
    final source = straight ? route.prints[index].witness.sourcePrint : null;
    final uncertain = source == null && !matches;
    final size = uncertain
        ? Size.square(length * 1.35)
        : Size(length * 1.25, math.max(crop.size.shortestSide * .89, length * .62));
    return IconButton(
      key: const Key('route-label-detail'),
      tooltip: tr('Obróć powiększenie ze zdjęcia', 'Flip the enlarged label'),
      padding: EdgeInsets.zero,
      onPressed: () => setState(() => flips += uncertain ? 1 : 2),
      icon: SizedBox(
          width: compare ? 114 : 96,
          height: compare ? 66 : 46,
          child: source != null
              ? RotatedBox(
                  quarterTurns: flips,
                  child: Image.memory(source,
                      fit: BoxFit.contain,
                      semanticLabel:
                          tr('Oryginalny wymiar', 'Printed dimension')))
              : isoPrintDetail(
                  source: widget.photo.preview,
                  original: original,
                  crop: crop,
                  size: size,
                  angle: -oriented.direction,
                  rotation: flips,
                )),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final problem = error == null
        ? null
        : Padding(
            key: warning,
            padding: const EdgeInsets.only(top: 6),
            child: Semantics(
                liveRegion: true,
                child: Text(error!,
                    key: const Key('offset-error'),
                    style: TextStyle(color: theme.colorScheme.error))));

    final run = straight
        ? index
        : first
            ? 0
            : last
                ? 2
                : 1;
    final p = route.prints[run];
    final span = projection ? offset!.arrows[leg] : p.witness.span;
    final box = projection
        ? p.witness.legs[leg].box
        : p.witness.unread && p.box == p.witness.lineBounds
            ? Rect.zero
            : p.box;
    String joint(String? id) => switch (id) {
      null => tr('Koniec rury', 'Pipe end'),
      'T1' => tr('Oś trójnika T1', 'Tee T1 centre'),
      _ => tr('Oś kolana $id', 'Elbow $id centre'),
    };
    final ends = tee != null && tee!.bends > 0
        ? '${joint(tee!.from(index))} / ${joint(tee!.to(index))}'
        : tee != null
        ? switch (index) {
            0 => tr('Przelot · od czoła do osi trójnika', 'Run · pipe end to tee centre'),
            1 => tr('Przelot · od osi trójnika do czoła', 'Run · tee centre to pipe end'),
            _ => tr('Odejście · od osi trójnika do czoła', 'Outlet · tee centre to pipe end'),
          }
        : straight &&
            (first || last) &&
            (fragment || elbow(first ? start : end))
        ? first
            ? tr('Początek · ${endName(start)}', 'Start · ${endName(start)}')
            : tr('Koniec · ${endName(end)}', 'End · ${endName(end)}')
        : first
            ? tr(
                'Od końca rury do osi kolana E1', 'Pipe end to elbow E1 centre')
            : last
                ? tr('Od osi kolana E$index do końca rury',
                    'Elbow E$index centre to pipe end')
                : tr('Między osiami kolan E$index i E${index + 1}',
                    'Elbow centres E$index to E${index + 1}');
    final step = fragment
        ? tr('Rura ${number(index)} · krok ${index + 1}/${values.length}',
            'Pipe ${number(index)} · step ${index + 1}/${values.length}')
        : straight
            ? tr('Rura ${index + 1} z ${values.length}',
                'Pipe ${index + 1} of ${values.length}')
            : first
                ? tr('Rura 1 · do kolana', 'Pipe 1 · to elbow')
                : last
                    ? tr('Rura 3 · od kolana', 'Pipe 3 · from elbow')
                    : tr('Skos · rzut $index z ${offset!.arrows.length}',
                        'Offset · leg $index of ${offset!.arrows.length}');
    final size = MediaQuery.sizeOf(context);
    final pinned =
        size.height - MediaQuery.viewInsetsOf(context).bottom > 470 &&
            MediaQuery.textScalerOf(context).scale(16) <= 23;
    // Keep the witness points visible while scrolling to confirm fittings.
    // Leave the entire form scrollable with the keyboard or large print.
    final pinPhoto = last && pinned &&
        MediaQuery.viewInsetsOf(context).bottom == 0 &&
        size.height - MediaQuery.paddingOf(context).vertical >= 510 &&
        MediaQuery.textScalerOf(context).scale(16) <= 20;
    final photo = ClipRRect(
      borderRadius: BorderRadius.circular(12),
      child: ColoredBox(
        color: Colors.white,
        child: SizedBox(
          height: (size.height * (size.height < 630 ? .235 : .29))
              .clamp(125, 300).toDouble(),
          child: LayoutBuilder(
            builder: (context, bounds) => _RoutePhoto(
              key: ValueKey((index, bounds.biggest)),
              size: bounds.biggest,
              photo: widget.photo,
              pipe: route.pipes[run],
              span: span,
              label: box,
              projection: projection,
              step: step,
              index: index,
              focus: fragment || p.witness.sourcePrint != null,
            ),
          ),
        ),
      ),
    );
    final header = Row(children: [
      Expanded(
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(step, style: theme.textTheme.titleMedium),
        Text(
            straight
                ? ends
                : tr('Krok ${index + 1} z ${values.length}',
                    'Step ${index + 1} of ${values.length}'),
            style: theme.textTheme.bodyMedium),
      ])),
      if (!box.isEmpty)
        _detail(box, span, compare: !projection && p.readings.length > 1),
    ]);
    final main = directions[offset?.along ?? index];
    final reference = chain?.references[index] ?? 1;
    return Scaffold(
        appBar: workshopAppBar(context,
            title: Text(tee != null
                ? tee!.bends > 0 ? tr('Sprawdź trasę', 'Check route')
                    : tr('Sprawdź trójnik', 'Check tee')
                : straight
                ? tr('Połącz rury', 'Join pipes')
                : tr('Połącz etaż', 'Join offset'))),
        body: SafeArea(
            child: Align(
                alignment: Alignment.topCenter,
                child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 650),
                    child: Column(children: [
                      LinearProgressIndicator(
                          value: (index + 1) / values.length),
                      if (pinned)
                        Padding(
                            padding: const EdgeInsets.fromLTRB(14, 6, 14, 2),
                            child: header),
                      if (pinPhoto)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(14, 8, 14, 0),
                          child: photo,
                        ),
                      Expanded(
                          child: SingleChildScrollView(
                              controller: scroll,
                              padding: EdgeInsets.fromLTRB(
                                  14, pinned ? 0 : 14, 14, 14),
                              child: Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    if (!pinned) header,
                                    if (!pinPhoto) ...[
                                      const SizedBox(height: 8),
                                      photo,
                                    ],
                                    const SizedBox(height: 14),
                                    Row(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          if (first || tee?.outlet == index) ...[
                                            Expanded(
                                                flex: 2,
                                                child: TextField(
                                                    key: Key(first ? 'offset-dn' : 'tee-outlet-dn'),
                                                    controller: first ? dn : outlet,
                                                    onChanged: _changed,
                                                    keyboardType:
                                                        TextInputType.number,
                                                    inputFormatters: [
                                                      FilteringTextInputFormatter
                                                          .digitsOnly,
                                                      LengthLimitingTextInputFormatter(
                                                          4)
                                                    ],
                                                    decoration:
                                                        InputDecoration(
                                                            labelText: first ? 'DN' : tr('DN odejścia', 'Outlet DN'),
                                                            border: const OutlineInputBorder()))),
                                            const SizedBox(width: 10)
                                          ],
                                          Expanded(
                                              flex: 3,
                                              child: TextField(
                                                  key: ValueKey(
                                                      'offset-mm-$index'),
                                                  controller: values[index],
                                                  onChanged: _changed,
                                                  keyboardType:
                                                      numberKeyboard(),
                                                  inputFormatters:
                                                      numberInputFormatters(),
                                                  decoration: InputDecoration(
                                                      labelText: projection
                                                          ? tr('Rzut (mm)',
                                                              'Leg (mm)')
                                                          : tr(
                                                              'Wymiar ISO (mm)',
                                                              'ISO length (mm)'),
                                                      border:
                                                          const OutlineInputBorder()))),
                                        ]),
                                    if (!projection && p.witness.label == LocalIsoLabel.corrected)
                                      Padding(padding: const EdgeInsets.only(top: 6),
                                          child: Text(tr('Wpisano ręcznie. Porównaj z oryginałem.',
                                              'Entered manually. Compare with the original.'))),
                                    if (!projection && p.witness.partial)
                                      Padding(
                                          padding:
                                              const EdgeInsets.only(top: 6),
                                          child: Text(
                                              tr('Może brakować cyfry. Sprawdź cały wymiar na oryginale.',
                                                  'A digit may be missing. Check the full dimension on the original.'),
                                              key: const Key(
                                                  'iso-partial-warning'),
                                              style:
                                                  theme.textTheme.titleSmall)),
                                    if (problem != null && nearValue) problem,
                                    if (_teePreview(theme) case final preview?) preview,
                                    if (!projection && p.readings.length > 1)
                                      _choices(p.readings),
                                    const SizedBox(height: 12),
                                    if (choose) ...[
                                      Text(
                                          !projection
                                              ? tr(
                                                  'Kierunek niebieskiej strzałki',
                                                  'Blue arrow direction')
                                              : tr('Kierunek zielonej strzałki',
                                                  'Green arrow direction'),
                                          style: theme.textTheme.titleMedium),
                                      Text(!projection
                                          ? tr('Sprawdź północ na rysunku.',
                                              'Check north on the drawing.')
                                          : tr(
                                              'Sprawdź ten rzut względem północy.',
                                              'Check this leg against north.')),
                                      const SizedBox(height: 6),
                                      Wrap(
                                          spacing: 8,
                                          runSpacing: 2,
                                          children: [
                                            for (final code in LocalIsoRoute
                                                .axes
                                                .where(allowed))
                                              ChoiceChip(
                                                  key: ValueKey(
                                                      'offset-axis-$code'),
                                                  label: Text(axis(code)),
                                                  selected:
                                                      directions[leg] == code,
                                                  onSelected: (_) => pick(code))
                                          ])
                                    ] else if (main != null) ...[
                                      Text(
                                          reference < 0
                                              ? tr(
                                                  '${axis(main)} · przeciwnie do rury ${number(-reference - 1)}',
                                                  '${axis(main)} · opposite pipe ${number(-reference - 1)}')
                                              : tr(
                                                  '${axis(main)} · jak na rurze ${number(reference - 1)}',
                                                  '${axis(main)} · same as pipe ${number(reference - 1)}'),
                                          style: theme.textTheme.titleMedium),
                                    ],
                                    if (straight && tee == null &&
                                        (first || last) &&
                                        main != null)
                                      _endChoice(main),
                                    if (last) ...[
                                      const SizedBox(height: 6),
                                      if (!straight)
                                        Wrap(spacing: 12, children: [
                                          for (final (i, code)
                                              in directions.indexed)
                                            if (code != null)
                                              Text(
                                                  '${axis(code)} · ${values[i + 1].text} mm')
                                        ]),
                                      CheckboxListTile(
                                          key: const Key('offset-confirm'),
                                          value: agreed,
                                          onChanged: (v) => setState(() {
                                                agreed = v == true;
                                                error = null;
                                              }),
                                          contentPadding: EdgeInsets.zero,
                                          controlAffinity:
                                              ListTileControlAffinity.leading,
                                          title: Text(tee != null && tee!.bends > 0
                                              ? tr('Trójnik BW i kolana 90° LR (${tee!.bends} szt.)',
                                                  'BW tee and 90° LR elbows (${tee!.bends})')
                                              : tee != null
                                              ? tr('To trójnik BW z trzema otwartymi końcami rur',
                                                  'BW tee with three open pipe ends')
                                              : straight
                                              ? tr(
                                                  'Kolana 90° LR spawane doczołowo ($fittings szt.)',
                                                  'Butt-welded 90° LR elbows ($fittings)')
                                              : tr(
                                                  'Dwa kolana 45° LR, spawane doczołowo',
                                                  'Two butt-welded 45° LR elbows')),
                                          subtitle: Text(tee != null && tee!.bends > 0
                                              ? tr('Przelot DN ${dn.text} · odejście DN ${outlet.text}. Trzy wolne końce. Wymiary do osi kształtek spawanych doczołowo.',
                                                  'Run DN ${dn.text} · outlet DN ${outlet.text}. Three free ends. Dimensions to butt-weld fitting centres.')
                                              : tee != null
                                              ? tr('Przelot DN ${dn.text} · odejście DN ${outlet.text}. Wymiary od osi trójnika do końców rur.',
                                                  'Run DN ${dn.text} · outlet DN ${outlet.text}. Dimensions from tee centre to pipe ends.')
                                              : straight &&
                                                  (fragment ||
                                                      elbow(start) ||
                                                      elbow(end))
                                              ? tr(
                                                  'DN ${dn.text} na całej trasie. Początek – ${endName(start)}. Koniec – ${endName(end)}.',
                                                  'DN ${dn.text} throughout. Start – ${endName(start)}. End – ${endName(end)}.')
                                              : tr(
                                                  'DN ${dn.text} na całej trasie. Oba końce otwarte. Wymiary do osi kolan.',
                                                  'DN ${dn.text} throughout. Both ends open. Dimensions to elbow centres.'))),
                                    ],
                                    if (problem != null && !nearValue) problem,
                                  ]))),
                      Padding(
                          padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
                          child: Row(children: [
                            if (!first) ...[
                              IconButton.outlined(
                                  key: const Key('offset-back'),
                                  tooltip:
                                      tr('Poprzedni krok', 'Previous step'),
                                  onPressed:
                                      busy ? null : () => move(index - 1),
                                  icon: const Icon(Icons.arrow_back)),
                              const SizedBox(width: 10)
                            ],
                            Expanded(
                                child: FilledButton.icon(
                                    key: const Key('offset-next'),
                                    onPressed: busy ? null : next,
                                    label: Text(last
                                        ? tr('Sprawdź w 3D', 'Check in 3D')
                                        : tr('Dalej', 'Next')),
                                    icon: Icon(last
                                        ? Icons.view_in_ar
                                        : Icons.arrow_forward))),
                          ])),
                    ])))));
  }
}

class _RoutePhoto extends StatefulWidget {
  const _RoutePhoto(
      {super.key,
      required this.photo,
      required this.size,
      required this.pipe,
      required this.span,
      required this.label,
      required this.projection,
      required this.step,
      required this.index,
      required this.focus});
  final IsoReferencePhoto photo;
  final Size size;
  final IsoDotLine pipe, span;
  final Rect label;
  final bool projection, focus;
  final int index;
  final String step;

  @override
  State<_RoutePhoto> createState() => _RoutePhotoState();
}

class _RoutePhotoState extends State<_RoutePhoto> {
  late final transform = TransformationController(frame());
  Matrix4 frame() {
    final view = widget.size;
    if (!widget.focus || view.isEmpty) return Matrix4.identity();
    final rect = Alignment.center.inscribe(
        applyBoxFit(BoxFit.contain, widget.photo.size, view).destination,
        Offset.zero & view);
    Offset point(Offset p) =>
        rect.topLeft + Offset(p.dx * rect.width, p.dy * rect.height);
    final span = Rect.fromPoints(point(widget.span.a), point(widget.span.b))
        .expandToInclude(
            Rect.fromPoints(point(widget.pipe.a), point(widget.pipe.b)));
    final scale = math
        .min(view.width * .72 / span.width, view.height * .60 / span.height)
        .clamp(1.0, 7.5)
        .toDouble();
    double shift(double p, double space) =>
        (space / 2 - p * scale).clamp(space * (1 - scale), 0.0).toDouble();
    return Matrix4.identity()
      ..setEntry(0, 0, scale)
      ..setEntry(1, 1, scale)
      ..setEntry(0, 3, shift(span.center.dx, view.width))
      ..setEntry(1, 3, shift(span.center.dy, view.height));
  }

  @override
  void dispose() {
    transform.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Stack(fit: StackFit.expand, children: [
      InteractiveViewer(
          key: ValueKey('offset-image-${widget.index}'),
          transformationController: transform,
          maxScale: 10,
          child: CustomPaint(
              foregroundPainter: _OffsetGuide(widget.photo.size, widget.pipe,
                  widget.span, widget.projection, widget.label, transform),
              child: Image(
                  image: widget.photo.preview,
                  fit: BoxFit.contain,
                  semanticLabel: widget.step))),
      if (widget.focus)
        Positioned(
            right: 2,
            top: 2,
            child: ValueListenableBuilder<Matrix4>(
                valueListenable: transform,
                builder: (context, matrix, _) {
                  final full = matrix.getMaxScaleOnAxis() < 1.01;
                  return IconButton.filledTonal(
                      key: const Key('route-fit-photo'),
                      tooltip: full
                          ? context.tr(pl: 'Pokaż rurę', en: 'Show pipe')
                          : context.tr(pl: 'Cały rysunek', en: 'Entire sheet'),
                      icon: Icon(
                          full ? Icons.zoom_in : Icons.fit_screen_outlined),
                      onPressed: () => transform.value =
                          full ? frame() : Matrix4.identity());
                }))
    ]);
  }
}

class _OffsetGuide extends CustomPainter {
  _OffsetGuide(this.photo, this.pipe, this.span, this.projection, this.label,
      this.transform)
      : super(repaint: transform);
  final TransformationController transform;
  final Rect label;
  final Size photo;
  final IsoDotLine pipe, span;
  final bool projection;
  @override
  void paint(Canvas canvas, Size size) {
    final rect = Alignment.center.inscribe(
        applyBoxFit(BoxFit.contain, photo, size).destination,
        Offset.zero & size);
    Offset pos(Offset p) =>
        rect.topLeft + Offset(rect.width * p.dx, rect.height * p.dy);
    final start = pos(pipe.a),
        end = pos(pipe.b),
        a = pos(span.a),
        b = pos(span.b);
    final arrow = projection ? b - a : end - start;
    final center =
        projection ? Offset.lerp(a, b, .8)! : Offset.lerp(start, end, .58)!;
    final zoom = transform.value.getMaxScaleOnAxis().clamp(1.0, 10.0);
    final len = math.min(10.0 / zoom, arrow.distance * .17);
    final u = arrow / arrow.distance;
    final normal = Offset(-u.dy, u.dx);
    final head = Path()..moveTo(center.dx, center.dy);
    for (final side in [-.58, .58]) {
      final point = center - u * len + normal * (len * side);
      head.lineTo(point.dx, point.dy);
    }
    head.close();
    for (final halo in [true, false]) {
      final paint = Paint()
        ..color = halo ? Colors.white : const Color(0xff145ac0)
        ..strokeWidth = (halo ? 5 : 3) / zoom
        ..strokeCap = StrokeCap.round;
      canvas.drawLine(start, end, paint);
      for (final point in [start, end]) {
        canvas.drawCircle(point, (halo ? 5 : 3.5) / zoom, paint);
      }
      paint
        ..color = halo ? Colors.white : const Color(0xff006857)
        ..strokeWidth = (halo ? 3.5 : 2) / zoom;
      canvas.save();
      if (!label.isEmpty) {
        canvas.clipRect(
            Rect.fromPoints(pos(label.topLeft), pos(label.bottomRight))
                .inflate(2),
            clipOp: ClipOp.difference);
      }
      for (final (p, q) in [(a, b), (b, a)]) {
        canvas.drawLine(p, Offset.lerp(p, q, .26)!, paint);
        canvas.drawCircle(p, (halo ? 4.5 : 3) / zoom, paint);
      }
      canvas.restore();
    }
    canvas.drawPath(
        head,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2 / zoom
          ..color = Colors.white);
    canvas.drawPath(
        head,
        Paint()
          ..color =
              projection ? const Color(0xff006857) : const Color(0xff145ac0));
  }

  @override
  bool shouldRepaint(_OffsetGuide old) =>
      pipe != old.pipe ||
      span != old.span ||
      photo != old.photo ||
      label != old.label ||
      projection != old.projection;
}
