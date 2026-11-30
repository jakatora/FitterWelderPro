import 'package:flutter/material.dart';
import 'pid_evrb_mesh.dart';
import 'pid_catalog.dart';
import 'pid_product_reference.dart';
import 'pid_mesh.dart';
import 'pid_reader.dart';
import 'pid_viewport.dart';

class EvrbPreview extends StatefulWidget {
  const EvrbPreview({required this.part, required this.polish, this.onLocate, super.key});
  final PipeTrace part;
  final bool polish;
  final void Function(EvrbSlot slot, String label)? onLocate;
  @override
  State<EvrbPreview> createState() => _EvrbPreviewState();
}

class _EvrbPreviewState extends State<EvrbPreview> {
  EvrbMember? selected;
  final previewKey = GlobalKey();
  double yaw = 2.58, pitch = .40;

  void select(EvrbMember? value, {bool reveal = false}) {
    setState(() {
      selected = value;
      yaw = value == EvrbMember.sight || value == EvrbMember.filter ? 2.85 : 2.58;
      pitch = value == EvrbMember.sight || value == EvrbMember.filter ? .28 : .40;
    });
    if (reveal && value != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final target = previewKey.currentContext;
        if (mounted && target != null) {
          Scrollable.ensureVisible(target, duration: const Duration(milliseconds: 230), alignment: .10);
        }
      });
    }
  }

  static const sheet =
      'https://assets.danfoss.com/documents/latest/561932/AI545818126633en-000101.pdf';
  Future<void> openReference(String url) => openPidProductReference(context, url, widget.polish);

  @override
  Widget build(BuildContext context) {
    final pl = widget.polish, member = selected;
    final version = EvrbVersion.find(widget.part.info.article);
    final pilots = version == EvrbVersion.twoPilots;
    final members = EvrbMember.forVersion(version);
    final painter = PipeModelPainter(PipeMesh([widget.part], evrbMember: member), yaw, pitch, 1.24,
        showLabels: false);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      const SizedBox(height: 6),
      DropdownButtonFormField<int>(
          key: ValueKey(member),
          initialValue: member?.index ?? -1,
          isExpanded: true,
          decoration: InputDecoration(labelText: pl ? 'Części zespołu' : 'Assembly members'),
          items: [
            DropdownMenuItem(
                value: -1, child: Text(pl ? 'Cały zespół EVRB' : 'Complete EVRB assembly')),
            for (final m in members) DropdownMenuItem(value: m.index, child: Text(pl ? m.pl : m.en))
          ],
          onChanged: (i) => select(i == null || i < 0 ? null : EvrbMember.values[i], reveal: true)),
      if (widget.part.info.evrbTags.isNotEmpty && !pilots) ...[
        const SizedBox(height: 8),
        Align(alignment: Alignment.centerLeft, child: Wrap(spacing: 6, runSpacing: 4, children: [
          for (final item in widget.part.info.evrbTags)
            if (members.any((m) => m.name == item.slot.name))
              ChoiceChip(label: Text(item.tag), selected: member?.name == item.slot.name,
                onSelected: (on) => select(on ? members.firstWhere((m) => m.name == item.slot.name) : null, reveal: true)),
        ])),
      ],
      const SizedBox(height:8),
      if (member != null) Padding(padding: const EdgeInsets.only(bottom: 6),
        child: Text([pl ? member.pl : member.en, ...widget.part.info.evrbTags.where((t)=> t.slot.name==member.name).map((t)=>t.tag)].join(' · '),
            style: Theme.of(context).textTheme.titleSmall)),
      ClipRRect(
          key: previewKey,
          borderRadius: BorderRadius.circular(10),
          child: ColoredBox(
              color: const Color(0xff111b26),
              child: SizedBox(
                  height: member == null ? 222 : 180,
                  child: GestureDetector(
                      onPanUpdate: (drag) => setState(() {
                            yaw += drag.delta.dx * .014;
                            pitch = (pitch - drag.delta.dy * .012).clamp(-1.25, 1.25);
                          }),
                      onTapUp: (tap) {
                        final clicked = painter.memberAt(tap.localPosition);
                        if (clicked != null) select(clicked);
                      },
                      child: CustomPaint(painter: painter))))),
      if (!pilots) ...[
        if (member != null && widget.onLocate != null &&
            widget.part.info.evrbTags.any((t) => t.slot.name == member.name))
          Align(alignment: Alignment.centerLeft, child: TextButton.icon(
            icon: const Icon(Icons.my_location, size: 18),
            label: Text(pl ? 'Pokaż tę część na arkuszu' : 'Locate this member on the drawing'),
            onPressed: () {
              final rows = widget.part.info.evrbTags.where((t) => t.slot.name == member.name);
              widget.onLocate!(rows.first.slot, [pl ? member.pl : member.en, ...rows.map((t) => t.tag)].join(' · '));
            })),
      ],
      if (pilots && member == null)
        Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(pl
                ? 'Schemat dwóch pilotów. Ich położenie i gabaryty korpusu wymagają rysunku tego wykonania.'
                : 'Two-pilot diagram. Pilot locations and body dimensions require the drawing for this item.')),
      Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
        Flexible(
            child: TextButton(
                onPressed: () => openReference(pilots ? evrbProductUrl : '$sheet#page=2'),
                child: Text(version == null
                    ? (pl ? 'Przykład · EVRB 032F6348' : 'Example · EVRB 032F6348')
                    : 'Danfoss EVRB · ${version.code}'))),
        if (member == null)
          TextButton.icon(
              icon: const Icon(Icons.rotate_right, size: 18),
              label: Text(pl ? 'Obróć blok' : 'Turn block'),
              onPressed: () => setState(() => yaw += 3.141592653589793)),
      ]),
      if (member == null && (version == null || version == EvrbVersion.checkSolenoid))
        ExpansionTile(
            tilePadding: EdgeInsets.zero,
            title: Text(version == EvrbVersion.checkSolenoid
                ? (pl ? 'Wymiary katalogowe' : 'Catalog dimensions')
                : (pl ? 'Wymiary przykładu katalogowego' : 'Example catalog dimensions')),
            subtitle: const Text('Danfoss EVRB · 032F6348'),
            children: [
              for (final (name, value) in [
                (pl ? 'Korpus · dł. × szer. × wys.' : 'Body · L × W × H', '150 × 48 × 45 mm'),
                (pl ? 'Szerokość z korkiem bocznym' : 'Overall width including side plug', '59 mm'),
                (
                  pl ? 'Wysokość do kołpaka' : 'Height to top of cap',
                  pl ? '103,25 mm' : '103.25 mm'
                ),
                (
                  pl ? 'Wysokość z pokazaną cewką' : 'Height with illustrated coil',
                  pl ? '108,15 mm' : '108.15 mm'
                )
              ])
                PidCatalogDimension(name, value),
              Align(
                  alignment: Alignment.centerLeft,
                  child: Text(pl
                      ? 'Numer wykonania zamontowanego na instalacji można potwierdzić w zestawieniu armatury lub na tabliczce.'
                      : 'Identify the installed version from the valve schedule or nameplate.')),
              Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(
                      onPressed: () => openReference('$sheet#page=5'),
                      icon: const Icon(Icons.open_in_new, size: 16),
                      label: Text(pl ? 'Rysunek Danfoss · str. 5' : 'Danfoss drawing · p. 5')))
            ]),
      if (member == null && pilots)
        Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Text(pl
                ? 'Blok trójdrogowy ze stali. Przyłącza wejściowe i wyjściowe G ¼. Producent dostarcza blok bez cewek.'
                : 'Three-way steel manifold. Inlet and outlet threads G ¼. Coils supplied separately.')),
      if (member != null)
        Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(pl ? member.detailPl : member.detailEn))
    ]);
  }
}
