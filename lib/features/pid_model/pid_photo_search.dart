part of 'pid_photo_reader.dart';

class _PhotoHit {
  _PhotoHit(this.mark, this.title, this.region, String extra)
      : words = normalizeForSearch('$title $extra'),
        code = normalizeForSearch(title).replaceAll(' ', '');
  final PhotoMark mark;
  final String title, words, code;
  final Rect region;
}

List<_PhotoHit> _photoHits(
    PidDrawing drawing, List<PidNote> notes, List<PipeTrace> parts, bool pl) {
  final hits = <_PhotoHit>[];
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
  for (final n in notes) {
    if (n.text.trim().isEmpty || !sheet.overlaps(n.box)) continue;
    final part = _partForLabel(n, byTag[n.text.trim().toUpperCase()] ?? const []);
    final area = n.box.intersect(sheet);
    hits.add(_PhotoHit(
        (note: n, part: part), n.text.trim(), area, n.caption(pl) ?? ''));
    if (part != null && part.info.evidence?.overlaps(area) == true) {
      represented.add(part);
    }
  }
  for (final p in parts) {
    if (represented.contains(p)) continue;
    final info = p.info;
    final tag = info.tag.trim();
    final route = info.route.trim();
    final code = info.instrumentCode;
    final title = tag.isNotEmpty
        ? (code != null && !tag.toUpperCase().startsWith(code)
            ? '$code $tag'
            : tag)
        : route.isNotEmpty
            ? route
            : info.original.trim();
    if (title.isEmpty) continue;
    final region = info.evidence ??
        Rect.fromPoints(Offset(p.x1, p.y1), Offset(p.x2, p.y2)).inflate(2);
    if (!region.isFinite || !sheet.overlaps(region)) continue;
    hits.add(_PhotoHit((note: null, part: p), title, region.intersect(sheet),
        '${info.label(pl)} $route ${info.original}'));
  }
  hits.sort((a, b) {
    final row = a.region.center.dy.compareTo(b.region.center.dy);
    return row == 0 ? a.region.center.dx.compareTo(b.region.center.dx) : row;
  });
  return hits;
}

class _PhotoSearch extends StatefulWidget {
  const _PhotoSearch(this.hits, this.drawing);
  final PidDrawing drawing;
  final List<_PhotoHit> hits;
  @override
  State<_PhotoSearch> createState() => _PhotoSearchState();
}

class _PhotoSearchState extends State<_PhotoSearch> {
  String query = '';
  @override
  Widget build(BuildContext context) {
    final normalized = normalizeForSearch(query);
    final words = normalized.split(' ');
    final code = normalized.replaceAll(' ', '');
    final found = normalized.isEmpty
        ? widget.hits
        : widget.hits
            .where((hit) =>
                hit.code.contains(code) || words.every(hit.words.contains))
            .toList();
    // Exact tag first, with repeated labels left in their order on the sheet.
    final exact = code.isEmpty
        ? const <_PhotoHit>[]
        : found.where((hit) => hit.code == code).toList();
    final matches = exact.isEmpty
        ? found
        : [...exact, ...found.where((hit) => hit.code != code)];
    return Scaffold(
      appBar: AppBar(
          title: Text(context.tr(pl: 'Szukaj na rysunku', en: 'Search drawing'))),
      body: SafeArea(
          child: Column(children: [
        Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 6),
            child: TextField(
                autofocus: true,
                textInputAction: TextInputAction.search,
                decoration: InputDecoration(
                    prefixIcon: const Icon(Icons.search),
                    labelText: context.tr(
                        pl: 'Oznaczenie lub opis', en: 'Tag or description'),
                    hintText:
                        context.tr(pl: 'np. PIC-101', en: 'e.g. PIC-101')),
                onChanged: (value) => setState(() => query = value))),
        Expanded(
            child: matches.isEmpty
                ? Center(
                    child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: Text(context.tr(
                            pl: 'Brak takiego oznaczenia na rysunku.',
                            en: 'No matching mark on this drawing.'))))
                : ListView.builder(
                    keyboardDismissBehavior:
                        ScrollViewKeyboardDismissBehavior.onDrag,
                    itemCount: matches.length,
                    itemBuilder: (_, i) {
                      final hit = matches[i];
                      final pl = context.language == AppLanguage.pl;
                      final point = hit.region.center;
                      final column = (point.dx * 3 / widget.drawing.width)
                          .floor()
                          .clamp(0, 2);
                      final row = (point.dy * 3 / widget.drawing.height)
                          .floor()
                          .clamp(0, 2);
                      final place = (pl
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
                      final description = hit.mark.note?.caption(pl) ??
                          hit.mark.part?.info.label(pl);
                      return ListTile(
                          title: Text(hit.title,
                              maxLines: 2, overflow: TextOverflow.ellipsis),
                          subtitle: Text(
                              [
                                if (description != null &&
                                    description != hit.title)
                                  description,
                                place
                              ].join(' · '),
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis),
                          trailing: const Icon(Icons.my_location_outlined),
                          onTap: () => Navigator.pop(context, hit));
                    })),
      ])),
    );
  }
}
