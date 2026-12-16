part of 'pid_photo_reader.dart';

typedef _PhotoSelection = ({List<_PhotoHit> hits, int index, String query});

String _searchableDn(PidInfo info) =>
    info.dnOrigin == 'conflict' ? '' : info.dn.trim();

String _searchableRoute(PidInfo info) =>
    info.routeConflict ? '' : info.route.trim();

// These numbers identify functions of a single station. Keep the original
// evidence region and the same work item for all of its internal labels.
String _evrbLabel(PidInfo info, bool pl, String query) {
  final id = normalizeForSearch(query).replaceAll(' ', '').replaceFirst(RegExp(r'^evrb'), '');
  final tags = info.evrbTags;
  final match = tags.where((t) => t.tag.replaceAll('.', '') == id).singleOrNull;
  if (match == null) {
    return '${pl ? 'Oznaczenia zespołu' : 'Assembly tags'}: ${tags.map((t) => t.tag).join(' · ')}';
  }
  final slot = switch (match.slot) {
    EvrbSlot.check => pl ? 'Sekcja odcinająco-zwrotna' : 'Stop/check section',
    EvrbSlot.sight => pl ? 'Wziernik' : 'Sight glass',
    EvrbSlot.solenoid => pl ? 'Sekcja elektromagnetyczna' : 'Solenoid section',
    EvrbSlot.filter => pl ? 'Filtr' : 'Strainer',
    EvrbSlot.regulator => pl ? 'Sekcja regulacyjna' : 'Regulating section',
  };
  return '${match.tag} · $slot · EVRB';
}

bool _searchablePart(PidInfo info) =>
    info.article.trim().isNotEmpty ||
    (info.kind == PidKind.evrb && info.evrbTags.isNotEmpty) ||
    info.tag.trim().isNotEmpty ||
    _searchableRoute(info).isNotEmpty ||
    info.original.trim().isNotEmpty ||
    info.legendCaption.isNotEmpty ||
    _searchableDn(info).isNotEmpty ||
    info.pipeFluidCode.isNotEmpty;

class _PhotoHit {
  _PhotoHit(this.mark, this.title, this.region, String extra, {this.arrowPlace})
      : words = normalizeForSearch('$title $extra'),
        code = normalizeForSearch(title).replaceAll(' ', '');
  final PhotoMark mark;
  final String title, words, code;
  final Rect region;
  final Offset? arrowPlace;

  // A printed PI must not match PIC, "pipe" or a word in a translation.
  // P alone is ambiguous: an equipment tag P-101 is not a bare P field.
  bool hasInstrument(String prefix, String query) {
    final instrument = mark.part?.info.instrumentCode?.toLowerCase();
    final printed = instrument == prefix && !code.startsWith(prefix)
        ? '$instrument$code'
        : code;
    if (printed == query) return true;
    if (query == 'p' || query != prefix) return false;
    return printed.startsWith(query) &&
        printed.length > prefix.length &&
        _digit.hasMatch(printed[prefix.length]);
  }

  static final _digit = RegExp(r'[0-9]');

  // A number is an identifier here. Never offer V-120 for V-12, or
  // 27.04.15 for 27.04.1. Keep the optional instrument prefix searchable.
  bool hasNumber(String query, bool numeric) {
    final info = mark.part?.info;
    bool matches(String value) => value == query ||
        (numeric && value.replaceFirst(_letters, '') == query);
    if (matches(code)) return true;
    if (arrowPlace != null && (info == null || info.localRoute ||
        RegExp(r'^L-\d+$').hasMatch(info.route))) {
      return false;
    }
    if (info == null) return false;
    if (info.kind == PidKind.evrb) {
      for (final member in info.evrbTags) {
        final id = member.tag.replaceAll('.', '');
        if (query == id || query == 'evrb$id') return true;
      }
    }
    final route = normalizeForSearch(_searchableRoute(info));
    if (matches(normalizeForSearch(info.tag).replaceAll(' ', '')) ||
        matches(route.replaceAll(' ', ''))) {
      return true;
    }
    // A route may have further fields after the diameter. HV00-32 should
    // find HV00-32-VA-6 but must never match HV00-320-VA-6.
    if (!numeric && route.isNotEmpty) {
      var start = '';
      for (final field in route.split(' ')) {
        start += field;
        if (start == query) return true;
        if (!query.startsWith(start)) break;
      }
    }
    return false;
  }

  static final _letters = RegExp(r'^[a-z]+');

  bool hasDn(String size) {
    final info = mark.part?.info;
    if (info != null && info.dnOrigin == 'conflict') return false;
    if (info != null && info.dn.trim().isNotEmpty) {
      return _searchableDn(info) == size;
    }
    // A standalone printed label is a search target, not a pipe assignment.
    return mark.note != null && code == 'dn$size';
  }
}

List<_PhotoHit> _photoHits(PidDrawing drawing, List<PidNote> notes,
    List<PipeTrace> parts, bool pl, List<GuideEntry> guide) {
  final hits = <_PhotoHit>[];
  final names = legendNameLookup(guide);
  String aliases(PidInfo info) {
    final code = info.instrumentCode;
    final entry = guideForPart(info, guide) ??
        (code == null ? null : guideForMark(code, guide));
    return [
      info.noun(true),
      info.noun(false),
      info.original,
      info.legendCaption,
      _searchableRoute(info),
      if (info.kind == PidKind.evrb) 'EVRB',
      if (code != null) code,
      if (_searchableDn(info).isNotEmpty) 'DN ${_searchableDn(info)}',
      if (entry != null) ...[
        entry.title(true),
        entry.title(false),
        ...entry.names,
      ],
    ].join(' ');
  }

  final byTag = <String, List<PipeTrace>>{};
  for (final part in parts) {
    final tag = part.info.tag.trim().toUpperCase();
    if (tag.isNotEmpty && part.info.source != PidSource.candidate) {
      (byTag[tag] ??= []).add(part);
    }
  }
  final sheet =
      Rect.fromLTWH(0, 0, drawing.width.toDouble(), drawing.height.toDouble());
  final represented = <PipeTrace>{};
  final positions = _labelPositions(notes);
  final labels = <(String, Rect)>{};
  for (final n in notes) {
    final tag = n.text.trim().toUpperCase();
    if (tag.isEmpty || !sheet.overlaps(n.box) || !labels.add((tag, n.box))) {
      continue;
    }
    final part =
        _partForLabel(n, byTag[tag] ?? const [], positions[tag]!);
    final area = n.box.intersect(sheet);
    hits.add(_PhotoHit((note: n, part: part), n.text.trim(), area,
        [
          n.caption(pl) ?? '',
          ...names(n.text),
          if (part != null) aliases(part.info),
        ].join(' ')));
    if (part != null && part.info.evidence?.overlaps(area) == true) {
      represented.add(part);
    }
  }
  for (final p in parts) {
    if (represented.contains(p)) continue;
    final info = p.info;
    if (!_searchablePart(info)) continue;
    final tag = info.tag.trim();
    final route = _searchableRoute(info);
    final code = info.instrumentCode;
    final title = tag.isNotEmpty
        ? (code != null && !tag.toUpperCase().startsWith(code)
            ? '$code $tag'
            : tag)
        : code ??
            (route.isNotEmpty
                ? route
                : info.original.trim().isNotEmpty
                    ? info.original.trim()
                    : _searchableDn(info).isNotEmpty
                        ? '${info.noun(pl)} DN ${_searchableDn(info)}'
                        : info.noun(pl));
    final region = info.evidence ??
        Rect.fromPoints(Offset(p.x1, p.y1), Offset(p.x2, p.y2)).inflate(2);
    if (!region.isFinite || !sheet.overlaps(region)) continue;
    hits.add(_PhotoHit(
        (note: null, part: p), title, region.intersect(sheet), aliases(info)));
  }
  hits.sort((a, b) {
    final row = a.region.center.dy.compareTo(b.region.center.dy);
    return row == 0 ? a.region.center.dx.compareTo(b.region.center.dx) : row;
  });
  return hits;
}

String _sheetPlace(Offset point, PidDrawing drawing, bool pl, {int turns = 0}) {
  final pos = _viewPoint(Offset(point.dx / drawing.width, point.dy / drawing.height),
      const Size(1, 1), turns);
  final column = (pos.dx * 3)
      .floor()
      .clamp(0, 2);
  final row = (pos.dy * 3)
      .floor()
      .clamp(0, 2);
  return (pl
      ? const [
          'góra po lewej',
          'góra pośrodku',
          'góra po prawej',
          'środek po lewej',
          'środek arkusza',
          'środek po prawej',
          'dół po lewej',
          'dół pośrodku',
          'dół po prawej'
        ]
      : const [
          'top left',
          'top centre',
          'top right',
          'centre left',
          'sheet centre',
          'centre right',
          'bottom left',
          'bottom centre',
          'bottom right'
        ])[row * 3 + column];
}

class _PhotoSearch extends StatefulWidget {
  const _PhotoSearch(this.hits, this.drawing, this.initialQuery, this.guide,
      {this.onArrow, this.turns = 0});
  final int turns;
  final _ArrowChoice? onArrow;
  final List<GuideEntry> guide;
  final String initialQuery;
  final PidDrawing drawing;
  final List<_PhotoHit> hits;
  @override
  State<_PhotoSearch> createState() => _PhotoSearchState();
}

class _PhotoSearchState extends State<_PhotoSearch> {
  late final text = TextEditingController(text: widget.initialQuery);
  static final _size = RegExp(r'\bdn *(\d+)\b');
  static final _number = RegExp(r'^\d+[a-z]?$');
  static final _tag = RegExp(r'^([a-z]{1,5})(?:\d+[a-z]?)?$');
  Set<String> get fluidCodes => {
    for (final hit in widget.hits)
      if (hit.mark.part?.info.pipeFluidCode case final code? when code.isNotEmpty)
        normalizeForSearch(code).replaceAll(' ', ''),
  };
  late final variants = {
    for (final entry in widget.guide)
      if (entry.source == 'legend' && entry.labels.length > 1)
        for (final name in entry.names) normalizeForSearch(name),
  };
  late final instruments = {
    for (final entry in widget.guide)
      if (entry.group == 'instrument')
        for (final symbol in entry.original.split(' / '))
          symbol.toLowerCase(): entry,
  };

  @override
  void dispose() {
    text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final query = text.text;
    final normalized = normalizeForSearch(query);
    final sizes = _size.allMatches(normalized).map((m) => m[1]!).toSet();
    final remainder = normalized.replaceAll(_size, ' ').trim();
    final words = remainder.split(' ');
    final code = remainder.replaceAll(' ', '');
    final prefix = _tag.firstMatch(code)?[1];
    final instrument = prefix != null && instruments.containsKey(prefix);
    final numeric = _number.hasMatch(code);
    // A guide can name an example catalogue item. A part number must
    // be supported by this drawing, not merely by its glossary.
    final partNumber = RegExp(r'^\d{3}[a-z]\d{4}$').hasMatch(code);
    final numbered = numeric || (prefix != null && prefix != code);
    final fluidOnly = remainder.startsWith('medium ') ||
        remainder.startsWith('fluid ');
    final fluidQuery = fluidOnly ? words.skip(1).join() : code;
    // When the user types a known fluid, a nozzle whose route happens
    // to contain those letters is not a fluid match. Preserve literal tags.
    final exactFluid = !instrument && !numeric && code.length > 1 &&
        fluidCodes.contains(code);
    bool matchesHit(_PhotoHit hit) {
      if (!sizes.every(hit.hasDn)) return false;
      final fluid = hit.mark.part?.info.pipeFluidCode ?? '';
      if (fluidQuery.isNotEmpty && fluid.isNotEmpty &&
          (fluidOnly || exactFluid) &&
          normalizeForSearch(fluid).replaceAll(' ', '') == fluidQuery) {
        return true;
      }
      if (fluidOnly) return false;
      if (exactFluid) return hit.code == code;
      final article = hit.mark.part?.info.article.trim() ?? '';
      if (article.isNotEmpty && code.isNotEmpty &&
          normalizeForSearch(article).replaceAll(' ', '') == code) {
        return true;
      }
      if (partNumber) return hit.code == code;
      if (instrument) return hit.hasInstrument(prefix, code);
      if (numbered) return hit.hasNumber(code, numeric);
      // A search for a complete variant must not match 'with' inside
      // 'without', or 'z' inside 'bez'. Partial names still list both.
      if (variants.contains(remainder)) {
        return ' ${hit.words} '.contains(' $remainder ');
      }
      return hit.code.contains(code) || words.every(hit.words.contains);
    }
    final found = normalized.isEmpty
        ? widget.hits
        : widget.hits.where(matchesHit).toList();
    // Exact tag first, with repeated labels left in their order on the sheet.
    final exact = code.isEmpty
        ? const <_PhotoHit>[]
        : found.where((hit) => hit.code == code).toList();
    final matches = exact.isEmpty
        ? found
        : [...exact, ...found.where((hit) => hit.code != code)];
    final arrows = widget.onArrow != null;
    void choose(int index) {
      if (arrows) {
        FocusScope.of(context).unfocus();
        final hit = matches[index];
        widget.onArrow!(hit.mark.part!, hit.region);
        return;
      }
      Navigator.pop<_PhotoSelection>(
          context, (hits: matches, index: index, query: query));
    }

    final media = MediaQuery.of(context);
    // Leave room to select a result without first dismissing the keyboard.
    // The title and count would otherwise push the first match off screen.
    final room = media.size.height - media.viewInsets.bottom - media.padding.vertical;
    final compact = media.viewInsets.bottom > 0 &&
        room < 195 + media.textScaler.scale(16) * 7;
    return Scaffold(
      appBar: compact ? null : AppBar(
          title: Text(arrows
              ? context.tr(pl: 'Sprawdź strzałki', en: 'Check arrows')
              : context.tr(pl: 'Szukaj na rysunku', en: 'Search drawing'))),
      body: SafeArea(
          child: Column(children: [
        if (!arrows || widget.hits.isNotEmpty)
        Padding(
            padding: compact
                ? EdgeInsets.fromLTRB(8, media.textScaler.scale(8) + 2, 8, 2)
                : const EdgeInsets.fromLTRB(16, 8, 16, 6),
            child: TextField(
                autofocus: !arrows,
                controller: text,
                onSubmitted: (_) {
                  if (matches.length == 1) choose(0);
                },
                textInputAction: TextInputAction.search,
                decoration: InputDecoration(
                    isDense: compact ? true : null,
                    prefixIcon: compact
                        ? IconButton(
                            tooltip: context.tr(pl: 'Schowaj klawiaturę', en: 'Hide keyboard'),
                            icon: const Icon(Icons.keyboard_hide_outlined),
                            onPressed: () => FocusScope.of(context).unfocus())
                        : const Icon(Icons.search),
                    suffixIcon: query.isEmpty
                        ? null
                        : IconButton(
                            tooltip: context.tr(
                                pl: 'Wyczyść wyszukiwanie', en: 'Clear search'),
                            icon: const Icon(Icons.clear),
                            onPressed: () => setState(text.clear),
                          ),
                    labelText: compact
                        ? context.tr(pl: 'Wyniki · ${matches.length}', en: 'Results · ${matches.length}')
                        : arrows
                        ? context.tr(pl: 'Linia, DN lub medium', en: 'Line, DN or fluid')
                        : context.tr(pl: 'Znak, DN lub medium', en: 'Tag, DN or fluid'),
                    hintText: arrows ? 'DN 32' : context.tr(
                        pl: 'np. zawór DN15', en: 'e.g. valve DN15')),
                onChanged: (_) => setState(() {}))),
        if (matches.isNotEmpty && !compact)
          Align(
              alignment: Alignment.centerLeft,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 6),
                child: Text(
                    arrows
                        ? context.tr(pl: 'Nieustalone kierunki · ${matches.length}',
                            en: 'Unconfirmed directions · ${matches.length}')
                        : '${context.tr(pl: 'Wyniki', en: 'Results')} · ${matches.length}',
                    style: Theme.of(context).textTheme.labelLarge),
              )),
        Expanded(
            child: matches.isEmpty
                ? Center(
                    child: SingleChildScrollView(
                        padding: const EdgeInsets.all(16),
                        child: !arrows
                            ? Text(context.tr(pl: 'Brak takiego oznaczenia na rysunku.',
                                en: 'No matching mark on this drawing.'))
                            : Column(mainAxisSize: MainAxisSize.min, children: [
                                Icon(widget.hits.isEmpty ? Icons.task_alt : Icons.filter_alt_outlined,
                                    size: 36, color: Theme.of(context).colorScheme.primary),
                                const SizedBox(height: 10),
                                Text(widget.hits.isEmpty
                                    ? context.tr(pl: 'Nie ma więcej strzałek do sprawdzenia.',
                                        en: 'No more arrows to check.')
                                    : context.tr(pl: 'Brak nieustalonych kierunków dla tego filtra.',
                                        en: 'No unconfirmed directions match this filter.'),
                                    textAlign: TextAlign.center),
                                const SizedBox(height: 12),
                                if (widget.hits.isEmpty)
                                  FilledButton(
                                    onPressed: () => Navigator.pop(context),
                                    child: Text(context.tr(pl: 'Wróć do zdjęcia', en: 'Back to photo')))
                                else
                                  FilledButton.tonal(
                                    key: const Key('pid-arrows-clear'),
                                    onPressed: () {
                                      FocusScope.of(context).unfocus();
                                      setState(text.clear);
                                    },
                                    child: Text(context.tr(
                                      pl: 'Pokaż pozostałe · ${widget.hits.length}',
                                      en: 'Show remaining · ${widget.hits.length}'))),
                              ])))
                : ListView.builder(
                    key: ValueKey(query),
                    keyboardDismissBehavior:
                        ScrollViewKeyboardDismissBehavior.onDrag,
                    itemCount: matches.length,
                    itemBuilder: (_, i) {
                      final hit = matches[i];
                      final pl = context.language == AppLanguage.pl;
                      final at = hit.arrowPlace;
                      final place = _sheetPlace(at == null ? hit.region.center :
                          Offset(at.dx * widget.drawing.width, at.dy * widget.drawing.height),
                          widget.drawing, pl, turns: widget.turns);
                      final info = hit.mark.part?.info;
                      final description = hit.mark.note?.caption(pl) ??
                          (info == null
                              ? null
                              : [
                                  instruments[info.instrumentCode?.toLowerCase()]
                                          ?.title(pl) ??
                                      info.noun(pl),
                                  if (_searchableDn(info).isNotEmpty)
                                    'DN ${_searchableDn(info)}',
                                ].join(' '));
                      return ListTile(
                          key: arrows ? ValueKey('pid-arrow-row-$i') : null,
                          visualDensity: compact ? VisualDensity.compact : null,
                          leading: at == null ? null : _ArrowLocator(at),
                          title: Text(hit.title,
                              maxLines: 2, overflow: TextOverflow.ellipsis),
                          subtitle: Text(
                            [
                              if (!arrows)
                                if (info?.lineContext(hit.title, pl) case final line?) line,
                              if (description != null &&
                                  description != hit.title)
                                description,
                              if (info?.kind == PidKind.evrb && info!.evrbTags.isNotEmpty)
                                _evrbLabel(info, pl, remainder),
                              if (info != null && info.article.trim().isNotEmpty)
                                '${pl ? 'Nr katalogowy' : 'Part no.'} ${info.article.trim()}',
                              if (info != null && info.pipeFluidCode.isNotEmpty)
                                '${pl ? 'Medium' : 'Fluid'} ${info.pipeFluidCode}',
                              if (info?.needsReview == true)
                                context.tr(
                                    pl: 'Do sprawdzenia', en: 'Check on sheet'),
                              place
                            ].join(' · '),
                          ),
                          trailing: Icon(arrows ? Icons.zoom_in : Icons.my_location_outlined),
                          onTap: () => choose(i));
                    })),
      ])),
    );
  }
}

class _PhotoPager extends StatelessWidget {
  const _PhotoPager(this.results,
      {required this.onShow, required this.onClose});
  final _PhotoSelection results;
  final ValueChanged<_PhotoSelection> onShow;
  final VoidCallback onClose;

  void move(int delta) {
    onShow((
      hits: results.hits,
      index: (results.index + delta) % results.hits.length,
      query: results.query
    ));
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final width = MediaQuery.sizeOf(context).width;
    final compact = width < 380 ||
        (width < 550 && MediaQuery.textScalerOf(context).scale(14) > 18);
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Material(
        color: colors.primaryContainer,
        borderRadius: BorderRadius.circular(12),
        child: Flex(
            direction: compact ? Axis.vertical : Axis.horizontal,
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(
                  flex: compact ? 0 : 1,
                  fit: FlexFit.tight,
                  child: Padding(
                      padding: EdgeInsets.fromLTRB(12, compact ? 6 : 0, 0, 0),
                      child: Text(results.query,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(color: colors.onPrimaryContainer)))),
              Row(mainAxisSize: MainAxisSize.min, children: [
                IconButton(
                    onPressed: () => move(-1),
                    tooltip: context.tr(
                        pl: 'Poprzedni wynik', en: 'Previous result'),
                    icon: const Icon(Icons.chevron_left)),
                Semantics(
                    liveRegion: true,
                    child: Text('${results.index + 1} / ${results.hits.length}',
                        style: TextStyle(
                            fontWeight: FontWeight.w600,
                            color: colors.onPrimaryContainer))),
                IconButton(
                    onPressed: () => move(1),
                    tooltip:
                        context.tr(pl: 'Następny wynik', en: 'Next result'),
                    icon: const Icon(Icons.chevron_right)),
                IconButton(
                    onPressed: onClose,
                    icon: const Icon(Icons.close),
                    tooltip:
                        context.tr(pl: 'Ukryj wyniki', en: 'Hide results')),
              ]),
            ]),
      ),
    );
  }
}
