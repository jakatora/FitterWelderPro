import '../../widgets/workshop_app_bar.dart';
import 'package:flutter/material.dart';
import 'pid_dexpi.dart';
import 'pid_continuation_summary.dart';
import 'pid_engineering_data.dart';

class PidRegisterView extends StatefulWidget {
  const PidRegisterView(
      {super.key,
      required this.name,
      required this.register,
      required this.pl,
      required this.hasDrawing,
      this.initialId,this.onFindContinuation,this.placed = const {}});
  final String? initialId;
  final ValueChanged<PidDrawingReference>? onFindContinuation;
  final String name;
  final DexpiRegister register;
  final bool pl, hasDrawing;
  final Set<String> placed;
  @override
  State<PidRegisterView> createState() => _PidRegisterViewState();
}

class _PidRegisterViewState extends State<PidRegisterView> {
  final query = TextEditingController();
  DexpiGroup? group;
  final history = <DexpiRegisterItem>[];
  String tr(String pl, String en) => widget.pl ? pl : en;
  @override
  void initState(){
    super.initState();
    final initial=widget.register.items[widget.initialId];
    if(initial!=null) history.add(initial);
  }

  @override
  void dispose() {
    query.dispose();
    super.dispose();
  }

  String groupName(DexpiGroup g) => switch (g) {
        DexpiGroup.equipment => tr('Urządzenia', 'Equipment'),
        DexpiGroup.port => tr('Króćce', 'Nozzles'),
        DexpiGroup.inline => tr('Elementy na linii', 'Inline parts'),
        DexpiGroup.line => tr('Rurociągi', 'Pipe segments'),
        DexpiGroup.instrument => tr('Aparatura', 'Instruments'),
      };
  IconData icon(DexpiGroup g) => switch (g) {
        DexpiGroup.equipment => Icons.precision_manufacturing_outlined,
        DexpiGroup.port => Icons.adjust,
        DexpiGroup.inline => Icons.settings_input_component,
        DexpiGroup.line => Icons.route_outlined,
        DexpiGroup.instrument => Icons.speed,
      };
  String size(DexpiRegisterItem item) {
    final ref = item.info.drawingReference!, sizes = ref.portSizes;
    if (sizes.length > 1 && sizes.every((s) => s.isNotEmpty) && sizes.toSet().length > 1) {
      return 'DN ${sizes.join(' / ')}';
    }
    return item.info.dn.isEmpty ? '' : 'DN ${item.info.dn}';
  }

  String identity(DexpiRegisterItem i) {
    final owner = widget.register.items[i.ownerId];
    return owner == null || i.group != DexpiGroup.port ? i.title : '${owner.title} / ${i.title}';
  }

  void inspect(DexpiRegisterItem i) => setState(() {
        final previous = history.indexOf(i);
        if (previous == -1) {
          history.add(i);
        } else {
          history.removeRange(previous + 1, history.length);
        }
      });
  Widget tile(DexpiRegisterItem i, {String? connection}) => ListTile(
      key: ValueKey('register-row-${i.id}'),
      leading: Icon(icon(i.group)),
      title: Text(identity(i)),
      subtitle: Text([
        i.name(widget.pl),
        if (size(i).isNotEmpty) size(i),
        if (connection != null) connection
      ].join(' · ')),
      trailing: const Icon(Icons.chevron_right),
      onTap: () => inspect(i));
  Widget heading(String s) => Padding(
      padding: const EdgeInsets.fromLTRB(16, 18, 16, 4),
      child: Text(s, style: Theme.of(context).textTheme.titleSmall));
  Widget detail(DexpiRegisterItem i) {
    final ref = i.info.drawingReference!,
        register = widget.register,
        parent = register.items[i.ownerId];
    final children = register.children[i.id] ?? const <DexpiRegisterItem>[];
    final neighbours = ref.links.where((l) => register.items.containsKey(l.itemId)).toList();
    final codes = ref.sizeCodes.where((v) => v.isNotEmpty).toSet();
    return ListView(padding: const EdgeInsets.only(bottom: 24), children: [
      Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
          child: Text(identity(i), style: Theme.of(context).textTheme.headlineSmall)),
      Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Text([i.name(widget.pl), if (size(i).isNotEmpty) size(i)].join(' · '),
              style: Theme.of(context).textTheme.titleMedium)),
      if(ref.continuation case final link?) Padding(
          padding:const EdgeInsets.fromLTRB(16,12,16,0),
          child:PidContinuationSummary(link,showLocalNumber:i.title!=link.number,onFind:widget.onFindContinuation==null?null:()=>widget.onFindContinuation!(ref))),
      if (widget.placed.contains(i.id))
        Align(
            alignment: AlignmentDirectional.centerStart,
            child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                child: OutlinedButton.icon(
                    icon: const Icon(Icons.place_outlined),
                    label: Text(tr('Pokaż na arkuszu', 'Show on drawing')),
                    onPressed: () => Navigator.pop(context, i.id)))),
      if (parent != null) ...[heading(tr('Należy do', 'Belongs to')), tile(parent)],
      if (neighbours.isNotEmpty) ...[
        heading(i.group == DexpiGroup.line
            ? tr('Krańce odcinka', 'Segment endpoints')
            : tr('Połączenia w projekcie', 'Project connections')),
        for (final edge in neighbours)
          tile(register.items[edge.itemId]!,
              connection: i.group == DexpiGroup.line ? null : edge.route)
      ],
      if (children.isNotEmpty) ...[
        heading(tr('Elementy składowe', 'Components')),
        for (final c in children) tile(c)
      ],
      if(i.info.equipmentReference case final data?) ...[
        heading(tr('Wymiary z projektu','Dimensions from project')),
        for(final d in data.dimensions)
          ListTile(dense:true,title:Text(widget.pl?d.measure.pl:d.measure.en),
              trailing:Text(d.display(widget.pl)),subtitle:d.sourceId!=i.id?Text(d.sourceId):null),
      ],
      heading(tr('Dane źródłowe', 'Source data')),
      ListTile(
          dense: true,
          title: Text(i.id),
          subtitle: Text(ref.type),
          leading: const Icon(Icons.code)),
      if (codes.isNotEmpty)
        ListTile(
            title: Text(codes.join(' / ')),
            subtitle: Text(tr('Oznaczenie rozmiaru w pliku', 'Size designation in file'))),
    ]);
  }

  String norm(String s) => s.toUpperCase().replaceAll(RegExp(r'[\s./_-]+'), '');
  @override
  Widget build(BuildContext context) {
    final items = widget.register.items.values, selected = history.lastOrNull;
    final q = norm(query.text);
    final rows = items
        .where((i) =>
            (group == null || i.group == group) &&
            (q.isEmpty ||
                norm([identity(i), i.id, i.name(widget.pl), size(i), i.info.drawingReference!.type, ...?i.info.drawingReference!.continuation?.json().values]
                        .join(' '))
                    .contains(q)))
        .toList();
    final counts = <DexpiGroup, int>{};
    for (final i in items) {
      counts[i.group] = (counts[i.group] ?? 0) + 1;
    }
    return PopScope(
        canPop: history.isEmpty,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop && history.isNotEmpty) setState(() => history.removeLast());
        },
        child: Scaffold(
            appBar: workshopAppBar(context,
                leading: BackButton(
                    onPressed: () => history.isEmpty
                        ? Navigator.pop(context)
                        : setState(() => history.removeLast())),
                title: Text(selected == null
                    ? tr('Wykaz projektu', 'Project register')
                    : tr('Karta elementu', 'Item details'))),
            body: SafeArea(
                child: Align(
                    alignment: Alignment.topCenter,
                    child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 800),
                        child: selected != null
                            ? detail(selected)
                            : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                                Padding(
                                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
                                    child: Text(widget.name,
                                        maxLines: 2,
                                        overflow: TextOverflow.ellipsis,
                                        style: Theme.of(context).textTheme.titleMedium)),
                                if (!widget.hasDrawing)
                                  Padding(
                                      padding: const EdgeInsets.fromLTRB(16, 2, 16, 8),
                                      child: Text(tr(
                                          'Plik zawiera dane części. Brakuje geometrii potrzebnej do wyświetlenia arkusza.',
                                          'This file contains part data. Drawing geometry is unavailable.'))),
                                Padding(
                                    padding: const EdgeInsets.fromLTRB(16, 6, 16, 6),
                                    child: TextField(
                                        controller: query,
                                        onChanged: (_) => setState(() {}),
                                        decoration: InputDecoration(
                                            prefixIcon: const Icon(Icons.search),
                                            hintText: tr('Szukaj części, oznaczenia lub DN',
                                                'Search parts, tags or DN'),
                                            suffixIcon: query.text.isEmpty
                                                ? null
                                                : IconButton(
                                                    tooltip: tr('Wyczyść', 'Clear'),
                                                    icon: const Icon(Icons.close),
                                                    onPressed: () => setState(query.clear))))),
                                SingleChildScrollView(
                                    scrollDirection: Axis.horizontal,
                                    padding: const EdgeInsets.symmetric(horizontal: 16),
                                    child: Row(children: [
                                      for (final g in <DexpiGroup?>[
                                        null,
                                        ...DexpiGroup.values.where(counts.containsKey)
                                      ])
                                        Padding(
                                            padding: const EdgeInsetsDirectional.only(end: 8),
                                            child: ChoiceChip(
                                                label: Text(
                                                    '${g == null ? tr('Wszystkie', 'All') : groupName(g)} (${g == null ? items.length : counts[g]})'),
                                                selected: group == g,
                                                onSelected: (_) => setState(() => group = g)))
                                    ])),
                                if (widget.register.omitted > 0)
                                  Padding(
                                      padding:
                                          const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                                      child: Text(tr(
                                          'Pominięte wpisy bez jednoznacznych danych: ${widget.register.omitted}',
                                          'Entries with insufficient identifying data: ${widget.register.omitted}'))),
                                const Divider(height: 12),
                                Expanded(
                                    child: rows.isEmpty
                                        ? Center(
                                            child: Text(
                                                tr('Brak pasujących części', 'No matching parts')))
                                        : ListView.builder(
                                            key: ValueKey((group, q)),
                                            itemCount: rows.length,
                                            itemBuilder: (_, n) => tile(rows[n]))),
                              ]))))));
  }
}
