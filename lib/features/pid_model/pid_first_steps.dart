part of 'pid_photo_reader.dart';

bool _possibleValve(PidInfo? info) =>
    info != null &&
    info.kind == PidKind.valve &&
    info.source == PidSource.candidate &&
    info.displayedValve == ValveType.unknown &&
    info.legendCaption.isEmpty;

String _possibleValveTitle(PidInfo info, bool pl) => [
      pl ? 'Możliwy zawór' : 'Possible valve',
      if (info.tag.trim().isNotEmpty) info.tag.trim(),
    ].join(' ');

/// Examples are independent anchors, never inferred upstream/downstream links.
/// Show one point per concept and prefer explicitly identified objects.
List<_PhotoHit> _readingPoints(PidPhotoReader sheet) {
  final box = Rect.fromLTWH(
      0, 0, sheet.drawing.width.toDouble(), sheet.drawing.height.toDouble());
  final found = <int, _PhotoHit>{};
  for (final p in sheet.parts) {
    final info = p.info;
    if (info.needsReview || !p.length.isFinite) continue;
    final rank = switch (info.kind) {
      PidKind.pipe when p.length > 0 && info.flowMark?.visible == true => 0,
      PidKind.pump || PidKind.tank || PidKind.vessel => 1,
      PidKind.valve || PidKind.evrb => 2,
      PidKind.instrument when info.instrumentCode != null => 3,
      PidKind.pipe when p.length > 0 && _searchablePart(info) => 4,
      PidKind.instrumentLine when p.length > 0 => 5,
      _ => null,
    };
    if (rank == null || found.containsKey(rank)) continue;
    final ends =
        Rect.fromPoints(Offset(p.x1, p.y1), Offset(p.x2, p.y2)).inflate(6);
    final area = (_isLine(p) ? _includeArrow(ends, p) : info.evidence ?? ends)
        .intersect(box);
    if (!area.isFinite || area.isEmpty) continue;
    if (rank == 0) {
      final tip =
          info.flowMark!.position(Offset(p.x1, p.y1), Offset(p.x2, p.y2));
      if (!box.contains(tip)) continue;
    }
    found[rank] = _PhotoHit((note: null, part: p), info.tag, area, '');
  }
  // An isolated instrument label can be decoded without attaching it to a
  // nearby line or guessing what a single P stands for.
  final identifiers = <String, _PhotoHit>{};
  final code = RegExp(r'^([PTFL]IC?|[PTFL]T)(?:[ -]?[0-9]+(?:[./][0-9]+)*)?$');
  final instrument = found[3]?.mark.part?.info.instrumentCode;
  for (final n in sheet.notes) {
    if (identifiers.length >= 4) break;
    final name = n.text.trim().toUpperCase();
    final prefix = code.firstMatch(name)?[1];
    if (prefix == null ||
        instrument == prefix ||
        identifiers.containsKey(prefix) ||
        !n.box.isFinite ||
        n.box.isEmpty ||
        !box.overlaps(n.box)) {
      continue;
    }
    identifiers[prefix] =
        _PhotoHit((note: n, part: null), name, n.box.intersect(box), '');
  }
  // A raw scan can contain only unverified shapes. Give the reader one
  // explicit check on the original without promoting a detection to a fact.
  if (found.isEmpty && identifiers.isEmpty) {
    for (final p in sheet.parts) {
      final area = p.info.evidence;
      if (!_possibleValve(p.info) ||
          area == null ||
          !area.isFinite ||
          area.isEmpty ||
          !box.overlaps(area) ||
          !p.length.isFinite ||
          p.info.tag.trim().isEmpty ||
          !area.contains(Offset((p.x1 + p.x2) / 2, (p.y1 + p.y2) / 2))) {
        continue;
      }
      return [
        _PhotoHit((note: null, part: p), p.info.tag, area.intersect(box), '')
      ];
    }
  }
  return [
    for (int i = 0; i <= 5; i++)
      if (found[i] case final hit?) hit,
    ...identifiers.values,
  ];
}

String _readHint(PhotoMark mark, bool pl, int turns) {
  String tr(String p, String e) => pl ? p : e;
  final p = mark.part, info = p?.info;
  if (p == null || info?.instrumentCode != null) {
    final raw = info?.instrumentCode ?? mark.note!.text.trim().toUpperCase();
    final code = RegExp(r'^[A-Z]+').firstMatch(raw)!.group(0)!;
    final quantity = switch (code[0]) {
      'P' => tr('ciśnienie', 'pressure'),
      'T' => tr('temperatura', 'temperature'),
      'F' => tr('przepływ', 'flow'),
      _ => tr('poziom', 'level')
    };
    return [
          '${code[0]} – $quantity',
          if (code[1] == 'I')
            tr('I – wskazanie', 'I – indication')
          else
            tr('T – przetwornik', 'T – transmitter'),
          if (code.endsWith('C')) tr('C – regulacja', 'C – control'),
        ].join(' · ') +
        tr('. Odszukaj linię wychodzącą z symbolu i sprawdź w legendzie, co oznacza.',
            '. Follow the line leaving this symbol and check its meaning in the legend.');
  }
  switch (p.info.kind) {
    case PidKind.pipe:
      final arrow = info!.flowMark;
      final dn = _searchableDn(info);
      return [
        if (arrow?.source == PidFlowSource.user)
          tr('Według wpisu użytkownika kierunek na ekranie to ${arrow!.direction(Offset(p.x1, p.y1), Offset(p.x2, p.y2), true, turns: turns)}. Porównaj z grotem na oryginale.',
              'The user marked the direction as ${arrow.direction(Offset(p.x1, p.y1), Offset(p.x2, p.y2), false, turns: turns)} in this view. Check against the original arrowhead.')
        else if (arrow != null && arrow.visible)
          tr('Na tym widoku strzałka wskazuje ${arrow.direction(Offset(p.x1, p.y1), Offset(p.x2, p.y2), true, turns: turns)}. Idź wzrokiem po tej linii do pierwszego symbolu.',
              'In this view the arrow points ${arrow.direction(Offset(p.x1, p.y1), Offset(p.x2, p.y2), false, turns: turns)}. Follow this line to the first symbol.')
        else
          tr('Sprawdź, gdzie na tej rurze jest grot strzałki. Bez niego nie zakładaj kierunku przepływu.',
              'Look for an arrowhead on this pipe. Do not assume a flow direction without it.'),
        if (dn.isNotEmpty)
          tr('DN to rozmiar nominalny rury.', 'DN is the nominal pipe size.'),
        if (info.pipeFluidCode.isEmpty)
          tr('Sprawdź w legendzie, co płynie w rurze.',
              'Check the legend for what flows in the pipe.'),
      ].join(' ');
    case PidKind.valve:
      if (_possibleValve(p.info)) {
        final dn = _searchableDn(p.info);
        return [
          tr('Porównaj znak z legendą. Zawór może regulować lub odcinać przepływ. Symbol nie pokazuje, czy jest teraz otwarty.',
              'Compare the mark with the legend. A valve can regulate or stop flow. The symbol does not tell you if it is open now.'),
          if (dn.isNotEmpty &&
              p.info.dnOrigin == 'route' &&
              !p.info.routeConflict)
            tr('DN $dn pochodzi z oznaczenia rury. Sprawdź rozmiar zaworu w wykazie armatury.',
                'DN $dn comes from the pipe label. Check the valve size in the valve list.')
          else if (dn.isNotEmpty && !p.info.routeConflict)
            tr('Sprawdź w wykazie armatury, czy DN $dn dotyczy tego zaworu.',
                'Check the valve list to see whether DN $dn applies to this valve.'),
        ].join(' ');
      }
      final action = switch (p.info.displayedValve) {
        ValveType.butterfly => tr(
            'W przepustnicy obracający się dysk zmienia prześwit rury.',
            'A rotating disc changes the opening in this butterfly valve.'),
        ValveType.check => tr(
            'Zawór zwrotny ogranicza cofanie się medium. Sprawdź dozwolony kierunek w legendzie.',
            'A check valve limits reverse flow. Check the permitted direction against the legend.'),
        ValveType.ball => tr(
            'W środku obraca się kula z otworem. Od jej położenia zależy przepływ.',
            'A ball with a hole rotates inside. Its position determines the flow.'),
        ValveType.gate => tr(
            'W zasuwie element zamykający przesuwa się w poprzek przewodu.',
            'A gate moves across the pipe opening.'),
        ValveType.angle => tr(
            'W tym zaworze przyłącza są ustawione pod kątem. Odszukaj obie linie przy symbolu.',
            'The ports on this valve are at an angle. Find both lines at the symbol.'),
        _ => null,
      };
      if (action != null) {
        final dn = _searchableDn(p.info);
        return [
          action,
          if (dn.isNotEmpty)
            tr('DN $dn to rozmiar nominalny.', 'DN $dn is the nominal size.'),
          tr('Symbol nie potwierdza aktualnego położenia zaworu.',
              'The symbol does not confirm the current valve position.')
        ].join(' ');
      }
      return tr(
          'Zawór pozwala zmieniać lub odcinać przepływ zależnie od typu. Sprawdź symbol w legendzie. Nie zakładaj, że jest teraz otwarty.',
          'Depending on type, a valve can change or stop flow. Check the legend. Do not assume it is open now.');
    case PidKind.evrb:
      return tr(
          'To jeden zespół. Oznaczenia w ramce opisują jego funkcje. Znajdź przyłącza po obu stronach.',
          'This is one assembly. The marks inside describe its functions. Find the connections on either side.');
    case PidKind.pump:
      return tr(
          'Pompa tłoczy ciecz. Odszukaj strzałki po obu stronach pompy, aby rozpoznać wlot i wylot.',
          'The pump moves liquid. Look for arrows on either side to identify the inlet and outlet.');
    case PidKind.instrumentLine:
      return tr(
          'To połączenie aparatury. Sprawdź w legendzie rodzaj sygnału, zanim uznasz linię za rurę.',
          'This is an instrument connection. Check its signal type in the legend before treating it as a pipe.');
    case PidKind.instrument:
      return tr(
          'Przeczytaj cały kod. Pierwsza litera mówi, co mierzymy. Sprawdź, do którego miejsca prowadzi linia od symbolu.',
          'Read the whole code. The first letter tells you what is measured. Follow the line from this instrument to its measurement point.');
    default:
      return tr(
          'Znajdź króciec, czyli miejsce podłączenia rury do zbiornika. Podążaj po jednej linii do najbliższego symbolu.',
          'Find a nozzle where a pipe joins the vessel. Follow one line to its nearest symbol.');
  }
}
