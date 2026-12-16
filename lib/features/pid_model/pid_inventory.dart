import 'package:flutter/material.dart';
import '../../utils/decimal_parse.dart';
import 'pid_info.dart';
import 'pid_reader.dart';

enum _Group {
  all('Wszystkie', 'All'),
  equipment('Urządzenia', 'Equipment'),
  valves('Armatura', 'Valves'),
  pipes('Rury i króćce', 'Pipes and nozzles'),
  controls('Aparatura', 'Instrumentation'),
  review('Do sprawdzenia', 'To review');

  const _Group(this.pl, this.en);
  final String pl, en;
  bool matches(PidInfo i) => switch (this) {
        _Group.all => true,
        _Group.equipment => i.kind == PidKind.equipment || industrialFamilies.containsKey(i.kind),
        _Group.valves => i.kind == PidKind.valve || i.kind == PidKind.evrb,
        _Group.pipes =>
          i.kind == PidKind.pipe || i.kind == PidKind.nozzle || pidFittingNames.containsKey(i.kind),
        _Group.controls =>
          i.kind == PidKind.instrument || i.kind == PidKind.instrumentLine || i.controlMark,
        _Group.review => i.needsReview,
      };
}

class PidInventory extends StatefulWidget {
  const PidInventory(
      {super.key,
      required this.parts,
      required this.polish,
      this.turns = 0,
      this.reviewFirst = false,
      this.sourceThumbnail});
  final List<PipeTrace> parts;
  final bool polish, reviewFirst;
  final int turns;
  final Widget Function(PipeTrace)? sourceThumbnail;
  @override
  State<PidInventory> createState() => _PidInventoryState();
}

class _PidInventoryState extends State<PidInventory> {
  late _Group group = widget.reviewFirst ? _Group.review : _Group.all;
  final search = TextEditingController(), scroll = ScrollController();
  String get query => search.text.trim();
  String tr(String p, String e) => widget.polish ? p : e;
  String normalized(String s) =>
      s.toUpperCase().replaceAll(RegExp(r'[\s.,/_-]+'), '');
  late final entries = widget.parts.indexed.map((entry) {
    final (index, part) = entry;
    final info = part.info;
    final label = info.label(widget.polish);
    String number(double n) {
      final text = n == n.truncateToDouble() ? n.toInt().toString() : n.toString();
      return widget.polish ? text.replaceAll('.', ',') : text;
    }

    final od = info.odConflict ? null : info.outerDiameterMm;
    final wall = info.wallConflict ? null : info.wallMm;
    final metric = switch ((od, wall)) {
      (final double d, final double t) => 'Ø ${number(d)} × ${number(t)} mm',
      (final double d, null) => 'Ø ${number(d)} mm',
      (null, final double t) => '${tr("ścianka", "wall")} ${number(t)} mm',
      _ => '',
    };
    final mark = info.flowMark;
    final direction = mark?.visible == true
        ? mark!.direction(Offset(part.x1, part.y1), Offset(part.x2, part.y2), widget.polish, turns: widget.turns)
        : '';
    final size = Size((part.x2 - part.x1).abs(), (part.y2 - part.y1).abs());
    final Size(width: deltaX, height: deltaY) = widget.turns.isOdd ? size.flipped : size;
    final portAxis = info.kind==PidKind.pump && info.equipmentReference?.opposedPortsOnSymbol==true
        ? (deltaY>deltaX*3 ? tr('góra–dół','top–bottom') :
           deltaX>deltaY*3 ? tr('lewo–prawo','left–right') : tr('ukośnie','diagonal')) : '';
    final terms = normalized([
      portAxis,
      direction,
      ...info.evrbTags.map((item)=>item.tag),
      label,
      info.tag,
      info.route,
      info.from,
      info.to,
      info.original,
      info.article,
      info.drawingReference?.id ?? '',
      info.drawingReference?.type ?? '',
      ...?info.drawingReference?.sizeCodes,
      metric,
    ].join('|'));
    return (index: index, part: part, label: label, terms: terms, metric: metric, direction: direction, portAxis:portAxis);
  }).toList()
    ..sort((a, b) {
      final weightA = a.part.info.tag.isEmpty ? 1 : 0, weightB = b.part.info.tag.isEmpty ? 1 : 0;
      if (weightA != weightB) return weightA.compareTo(weightB);
      final n = a.label.compareTo(b.label);
      return n != 0 ? n : a.index.compareTo(b.index);
    });
  @override
  void dispose() {
    search.dispose();
    scroll.dispose();
    super.dispose();
  }

  void resetScroll() {
    if (scroll.hasClients) scroll.jumpTo(0);
  }

  @override
  Widget build(BuildContext context) {
    final needle = normalized(query);
    final dimension = RegExp(
            r'^(?:Ø|OD)\s*(\d+(?:[.,]\d+)?)(?:\s*[×x]\s*(\d+(?:[.,]\d+)?))?\s*(?:mm)?$',
            caseSensitive: false)
        .firstMatch(query);
    final od = parseDecimal(dimension?[1]);
    final wall = parseDecimal(dimension?[2]);
    final matches = entries.where((e) {
      final info = e.part.info;
      if (!group.matches(info)) return false;
      if (od == null) return e.terms.contains(needle);
      return !info.odConflict &&
          info.outerDiameterMm == od &&
          (wall == null || !info.wallConflict && info.wallMm == wall);
    }).toList();
    final rows = needle.isEmpty || od != null
        ? matches
        : [
            ...matches.where((e) => normalized(e.part.info.tag) == needle),
            ...matches.where((e) {
              final tag = normalized(e.part.info.tag);
              return tag != needle && tag.endsWith(needle);
            }),
            ...matches.where((e) => !normalized(e.part.info.tag).endsWith(needle)),
          ];
    final h = MediaQuery.sizeOf(context).height;
    return Dialog(
        insetPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 18),
        child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: 540, maxHeight: h * .8),
            child: Column(children: [
              Padding(
                  padding: const EdgeInsets.fromLTRB(18, 10, 6, 2),
                  child: Row(children: [
                    Expanded(
                        child: Text(tr('Elementy schematu', 'Drawing items'),
                            style: Theme.of(context).textTheme.titleLarge)),
                    const CloseButton()
                  ])),
              Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
                  child: TextField(
                      controller: search,
                      onChanged: (_) {
                        setState(() {});
                        resetScroll();
                      },
                      decoration: InputDecoration(
                          prefixIcon: const Icon(Icons.search),
                          hintText:
                              tr('Szukaj po nazwie, tagu lub DN', 'Search by name, tag or DN'),
                          suffixIcon: query.isEmpty
                              ? null
                              : IconButton(
                                  tooltip: tr('Wyczyść', 'Clear'),
                                  icon: const Icon(Icons.clear),
                                  onPressed: () {
                                    search.clear();
                                    setState(() {});
                                    resetScroll();
                                  })))),
              Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Row(children: [
                    Expanded(
                        child: DropdownButton<_Group>(
                            value: group,
                            isExpanded: true,
                            items: [
                              for (final g in _Group.values)
                                DropdownMenuItem(value: g, child: Text(widget.polish ? g.pl : g.en))
                            ],
                            onChanged: (g) {
                              if (g != null) {
                                setState(() => group = g);
                                resetScroll();
                              }
                            })),
                    const SizedBox(width: 16),
                    Text('${rows.length} / ${entries.length}',
                        style: Theme.of(context).textTheme.labelMedium)
                  ])),
              const Divider(height: 1),
              Expanded(
                  child: rows.isEmpty
                      ? Center(child: Text(tr('Brak pasujących elementów', 'No matching items')))
                      : ListView.builder(
                          controller: scroll,
                          itemCount: rows.length,
                          itemBuilder: (context, i) {
                            final row = rows[i], info = row.part.info;
                            final icon = switch (info.kind) {
                              PidKind.drawingMark => Icons.location_searching,
                              PidKind.pipe => Icons.timeline,
                              PidKind.instrument => Icons.speed,
                              PidKind.valve || PidKind.evrb => Icons.tune,
                              PidKind.nozzle => Icons.link,
                              _ => Icons.precision_manufacturing_outlined
                            };
                            final ends =
                                [info.from, info.to].where((s) => s.isNotEmpty).join(' · ');
                            return ListTile(
                                key: ValueKey('pid-inventory-${row.index}'),
                                leading: widget.sourceThumbnail != null &&
                                        (group == _Group.review ||
                                            needle.isNotEmpty && info.evidence != null)
                                    ? SizedBox(
                                        width: 56,
                                        height: 46,
                                        child: ClipRRect(
                                            borderRadius: BorderRadius.circular(4),
                                            child: widget.sourceThumbnail!(row.part)))
                                    : Icon(icon),
                                title: Text(row.label),
                                subtitle: Text([
                                  if(info.evrbTags.isNotEmpty && needle.isNotEmpty)
                                    ...info.evrbTags.where((item)=>normalized(item.tag).contains(needle)).map((item)=>item.tag),
                                  if(row.portAxis.isNotEmpty)
                                    '${tr("Przyłącza na schemacie","Connections on drawing")} · ${row.portAxis}',
                                  if (row.metric.isNotEmpty) row.metric,
                                  if (row.direction.isNotEmpty)
                                    '${tr("Przepływ", "Flow")} ${row.direction}',
                                  if (ends.isNotEmpty)
                                    ends
                                  else if (info.kind == PidKind.drawingMark)
                                    tr('Oznaczenie do sprawdzenia', 'Mark to review'),
                                  if (info.kind == PidKind.pipe || info.tag.isEmpty)
                                    '#${row.index + 1}'
                                ].where((s) => s.isNotEmpty).join(' · ')),
                                trailing: const Icon(Icons.chevron_right, size: 18),
                                onTap: () => Navigator.pop(context, row.part));
                          }))
            ])));
  }
}
