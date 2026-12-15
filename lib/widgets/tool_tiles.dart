import 'workshop_app_bar.dart';
import 'package:flutter/material.dart';

import '../i18n/app_language.dart';
import '../services/tool_usage.dart';
import '../theme/app_theme.dart';
import '../utils/haptic.dart';
import 'tool_registry.dart';

// Wspólne kafle narzędzi: wiersz listy (menu, wyniki wyszukiwania) i zwarty
// kafel (przypięte i ostatnio używane na ekranie głównym).
//
// Każdy cel dotyku ma co najmniej 56 dp wysokości (rękawica), a długie
// przytrzymanie przypina / odpina narzędzie na ekranie głównym.

/// Minimalna wysokość wiersza narzędzia. Rękawica spawalnicza trafia pewnie
/// dopiero w coś tej wielkości — a więcej zamieniłoby menu w długi przewijak.
const double kToolRowMinHeight = 56;

/// Przypina albo odpina narzędzie i mówi o tym wprost — długie przytrzymanie
/// bez potwierdzenia to akcja, której nikt nie zauważy.
Future<void> toggleToolPin(BuildContext context, ToolSpec tool) async {
  final title = tool.title(context);
  final pinnedMsg = context.tr(
    pl: 'Przypięto „$title" na ekranie głównym',
    en: 'Pinned "$title" to the home screen',
  );
  final unpinnedMsg = context.tr(
    pl: 'Odpięto „$title"',
    en: 'Unpinned "$title"',
  );
  final messenger = ScaffoldMessenger.maybeOf(context);
  Haptic.tap();
  final pinned = await ToolUsageStore.instance.toggleFavorite(tool.id);
  messenger
    ?..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(
      content: Text(pinned ? pinnedMsg : unpinnedMsg),
      duration: const Duration(seconds: 2),
    ));
}

String _pinHint(BuildContext context, bool pinned) => pinned
    ? context.tr(pl: 'odepnij z ekranu głównego', en: 'unpin from home')
    : context.tr(pl: 'przypnij na ekranie głównym', en: 'pin to home');

class _IconBox extends StatelessWidget {
  final IconData icon;
  final Color color;
  final double size;
  const _IconBox({required this.icon, required this.color, this.size = 40});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: color.withValues(alpha: 0.25)),
      ),
      child: Icon(icon, size: size * 0.55, color: color),
    );
  }
}

/// Wiersz narzędzia w menu i w wynikach wyszukiwania.
class ToolRow extends StatelessWidget {
  final ToolSpec tool;

  /// Pokazuje nad tytułem, z której sekcji jest narzędzie (wyniki
  /// wyszukiwania mieszają monter i spawacz).
  final bool showSection;

  final VoidCallback? onOpen;
  final Map<String, Object?> fields;
  const ToolRow(
      {super.key,
      required this.tool,
      this.onOpen,
      this.showSection = false,
      this.fields = const {}});

  String? _preview(BuildContext context) {
    final calculation = searchCalculation(tool, fields);
    if (calculation != null) {
      return context.tr(pl: calculation.pl, en: calculation.en);
    }
    if (needsPipeMaterial(tool, fields)) {
      final count = fields['qty'] == '' ? '' : "${fields['qty']} × ";
      final length = fields['length'] == '' ? '' : " · $count${fields['length']} mm";
      final size = "${fields['od']} × ${fields['wall']} mm$length";
      return context.tr(
        pl: "${size.replaceAll('.', ',')} · Wybierz materiał",
        en: '$size · Choose material',
      );
    }
    return null;
  }

  String _description(BuildContext context) {
    if (tool.id == 'pipe_weight' && showSection) {
      return context.tr(
        pl: 'Podaj OD × ściankę, np. 60,3 × 2 mm',
        en: 'Enter OD × wall, e.g. 60.3 × 2 mm',
      );
    }
    if (tool.id == 'welder_calculators' && fields['tab'] == 'pressure') {
      return context.tr(pl: 'Przelicz ciśnienie', en: 'Convert pressure');
    }
    final tag = fields['guide'];
    final angle = fields['angle'];
    if (tool.id == 'pid_model' && tag is String) {
      return context.tr(pl: 'Co oznacza $tag?', en: 'What does $tag mean?');
    }
    if (tool.id == 'elbow_cut' && angle is String) {
      return context.tr(
        pl: 'Żądany kąt ${angle.replaceAll(".", ",")}°',
        en: 'Target angle $angle°',
      );
    }
    return tool.subtitle(context);
  }

  @override
  Widget build(BuildContext context) {
    final preview = _preview(context);
    return ListenableBuilder(
      listenable: ToolUsageStore.instance,
      builder: (context, _) {
        final pinned = ToolUsageStore.instance.isFavorite(tool.id);
        return Padding(
          padding: const EdgeInsets.only(bottom: 6),
          child: Material(
            color: kCard,
            clipBehavior: Clip.antiAlias,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
              side: const BorderSide(color: kBorder),
            ),
            child: Semantics(
              button: true,
              onLongPressHint: _pinHint(context, pinned),
              child: InkWell(
                key: ValueKey('tool-row-${tool.id}'),
                onTap: onOpen ?? () => openTool(context, tool, fields: fields),
                onLongPress: () => toggleToolPin(context, tool),
                splashColor: tool.color.withValues(alpha: 0.10),
                highlightColor: tool.color.withValues(alpha: 0.05),
                child: ConstrainedBox(
                  constraints:
                      const BoxConstraints(minHeight: kToolRowMinHeight),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(10, 8, 6, 8),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(
                          children: [
                            _IconBox(icon: tool.icon, color: tool.color, size: 38),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  if (showSection)
                                    Text(
                                      tool.section.label(context).toUpperCase(),
                                      style: const TextStyle(
                                        fontSize: 10.5,
                                        fontWeight: FontWeight.w700,
                                        letterSpacing: 1.1,
                                        color: kTextMut,
                                      ),
                                    ),
                                  Text(
                                    fields['tab'] == 'pressure'
                                        ? _description(context)
                                        : tool.title(context),
                                    style: const TextStyle(
                                      fontSize: 15,
                                      fontWeight: FontWeight.w600,
                                      color: kText,
                                    ),
                                  ),
                                  if (preview == null) ...[
                                  const SizedBox(height: 2),
                                  // Jedna linia: menu ma być zwarte, a tytuł
                                  // sam mówi, co to za narzędzie.
                                  Text(
                                    _description(context),
                                    maxLines: MediaQuery.sizeOf(context).width < 400
                                        ? 2
                                        : 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      fontSize: 12.5,
                                      color: kTextSec,
                                      height: 1.3,
                                    ),
                                  ),
                                  ],
                                ],
                              ),
                            ),
                            IconButton(
                              key: ValueKey('pin-${tool.id}'),
                              tooltip: _pinHint(context, pinned),
                              onPressed: () => toggleToolPin(context, tool),
                              isSelected: pinned,
                              icon: const Icon(Icons.push_pin_outlined, size: 19, color: kTextSec),
                              selectedIcon: const Icon(Icons.push_pin,
                                  size: 19, color: kGold),
                            ),
                          ],
                        ),
                        if (preview != null)
                          Padding(
                            padding: const EdgeInsets.fromLTRB(2, 6, 8, 4),
                            child: Text(preview.replaceAllMapped(
                                RegExp(r'(\d) (kg|mm|MPa|kPa|Pa|psi|bar|mbar|atm)\b'),
                                (m) => '${m[1]}\u00a0${m[2]}'),
                                key: const ValueKey('tool-query-preview'),
                                style: const TextStyle(
                                    color: kArc, fontSize: 15,
                                    height: 1.4, fontWeight: FontWeight.w600)),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// Zwarty kafel na ekranie głównym (przypięte, ostatnio używane).
class ToolCompactTile extends StatelessWidget {
  final ToolSpec tool;

  /// Prefiks klucza — to samo narzędzie może być naraz przypięte i ostatnio
  /// używane, a testy muszą umieć wskazać konkretny kafel.
  final String keyPrefix;

  const ToolCompactTile({
    super.key,
    required this.tool,
    this.keyPrefix = 'tool-tile',
  });

  @override
  Widget build(BuildContext context) {
    final pinned = ToolUsageStore.instance.isFavorite(tool.id);
    return Material(
      color: kCard,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: const BorderSide(color: kBorder),
      ),
      child: Semantics(
        container: true,
        button: true,
        onLongPressHint: _pinHint(context, pinned),
        child: InkWell(
          key: ValueKey('$keyPrefix-${tool.id}'),
          onTap: () => openTool(context, tool),
          onLongPress: () => toggleToolPin(context, tool),
          splashColor: tool.color.withValues(alpha: 0.10),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: kToolRowMinHeight),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              child: Row(
                children: [
                  _IconBox(icon: tool.icon, color: tool.color, size: 36),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      tool.title(context),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                        color: kText,
                        height: 1.25,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Dwie kolumny o wysokości dopasowanej do treści — bez sztywnych proporcji,
/// więc powiększona czcionka systemowa nie ucina tekstu.
class TwoColumnTiles extends StatelessWidget {
  final List<Widget> children;
  final double gap;

  const TwoColumnTiles({super.key, required this.children, this.gap = 10});

  @override
  Widget build(BuildContext context) {
    if (MediaQuery.sizeOf(context).width < 400 ||
        MediaQuery.textScalerOf(context).scale(14) > 21) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var i = 0; i < children.length; i++)
            Padding(
                padding: EdgeInsets.only(top: i == 0 ? 0 : gap),
                child: children[i]),
        ],
      );
    }
    final rows = <Widget>[];
    for (var i = 0; i < children.length; i += 2) {
      rows.add(Padding(
        padding: EdgeInsets.only(bottom: i + 2 < children.length ? gap : 0),
        child: IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(child: children[i]),
              SizedBox(width: gap),
              Expanded(
                child: i + 1 < children.length
                    ? children[i + 1]
                    : const SizedBox.shrink(),
              ),
            ],
          ),
        ),
      ));
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: rows,
    );
  }
}

/// Etykieta sekcji / grupy: drobne wersaliki, jak w reszcie aplikacji.
class ToolSectionLabel extends StatelessWidget {
  final String text;
  final EdgeInsetsGeometry padding;
  const ToolSectionLabel(
    this.text, {
    super.key,
    this.padding = const EdgeInsets.fromLTRB(4, 16, 4, 8),
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: padding,
      child: Semantics(
        header: true,
        child: Text(
          text,
          style: const TextStyle(
            fontSize: 16,
            fontWeight: FontWeight.w700,
            color: kTextMut,
            letterSpacing: -0.3,
          ),
        ),
      ),
    );
  }
}

/// Menu sekcji (monter / spawacz): narzędzia pogrupowane, wiersze min. 56 dp.
/// Na szerokim ekranie (tablet) wiersze idą w dwóch kolumnach.
class ToolGroupedMenu extends StatefulWidget {
  final ToolSection section;

  /// Treść nad listą (np. ostrzeżenie o WPQR, podpowiedź).
  final List<Widget> header;

  const ToolGroupedMenu({
    super.key,
    required this.section,
    this.header = const [],
  });

  @override
  State<ToolGroupedMenu> createState() => _ToolGroupedMenuState();
}

class _ToolGroupedMenuState extends State<ToolGroupedMenu> {
  final _search = TextEditingController();
  String _query = '';

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    // Gwiazdki przypięcia muszą znać stan z dysku.
    ToolUsageStore.instance.load();
  }

  @override
  Widget build(BuildContext context) {
    final bottom = MediaQuery.viewPaddingOf(context).bottom;
    return LayoutBuilder(
      builder: (context, constraints) {
        final wide = constraints.maxWidth >= 700;
        final matches = _query.isEmpty
            ? const <ToolSearchHit>[]
            : searchTools(_query, context.language)
                .where((hit) => hit.tool.section == widget.section)
                .toList();
        final children = <Widget>[
          Card(color: const Color(0xFFE5F0E9),margin:const EdgeInsets.only(bottom:16),child:Padding(padding:const EdgeInsets.symmetric(horizontal:16,vertical:10),child:Row(children:[
            Expanded(child: Text(widget.section==ToolSection.fitter?context.tr(pl:'Montaż rurociągów',en:'Pipe fitting'):context.tr(pl:'Prace spawalnicze',en:'Welding workshop'),style:Theme.of(context).textTheme.titleLarge)),
            const SizedBox(width:8),
            SizedBox(width:96,height:55,child:Image.asset(widget.section==ToolSection.fitter?'assets/workshop/montaz.png':'assets/workshop/spawanie.png',fit:BoxFit.contain,excludeFromSemantics:true)),
          ]))),
          ...widget.header,
          TextField(
            controller: _search,
            onChanged: (value) => setState(() => _query = value.trim()),
            decoration: InputDecoration(
              labelText: MediaQuery.textScalerOf(context).scale(18) >= 24
                  ? context.tr(pl: 'Szukaj', en: 'Search')
                  : context.tr(pl: 'Szukaj w tym dziale', en: 'Search this section'),
              prefixIcon: const Icon(Icons.search),
              suffixIcon: _query.isEmpty
                  ? null
                  : IconButton(
                      tooltip: context.tr(pl: 'Wyczyść', en: 'Clear'),
                      icon: const Icon(Icons.close),
                      onPressed: () => setState(() {
                        _search.clear();
                        _query = '';
                      }),
                    ),
            ),
          ),
          if (_query.isNotEmpty) ...[
            const SizedBox(height: 12),
            if (matches.isEmpty)
              Text(context.tr(
                  pl: 'Brak pasujących narzędzi w tym dziale.',
                  en: 'No matching tools in this section.')),
            for (final hit in matches)
              ToolRow(tool: hit.tool, fields: hit.fields),
          ] else ...[
            const SizedBox(height: 12),
            _MenuGrid(
              wide: wide,
              children: [
                for (final group in groupsOf(widget.section))
                  _GroupLink(group: group),
              ],
            ),
          ],
        ];
        return Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1040),
            child: ListView(
              padding: EdgeInsets.fromLTRB(16, 16, 16, 20 + bottom),
              children: children,
            ),
          ),
        );
      },
    );
  }
}

class _MenuGrid extends StatelessWidget {
  const _MenuGrid({required this.wide, required this.children});
  final bool wide;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => wide
      ? TwoColumnTiles(gap: 10, children: children)
      : Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final child in children)
              Padding(padding: const EdgeInsets.only(bottom: 8), child: child),
          ],
        );
}

class _GroupLink extends StatelessWidget {
  const _GroupLink({required this.group});
  final ToolGroup group;

  @override
  Widget build(BuildContext context) {
    final tools = toolsInGroup(group);
    final examples = tools.take(2).map((t) => t.title(context)).join(' · ');
    final accent =
        group.section == ToolSection.fitter ? kArc : const Color(0xFF316781);
    return Material(
      color: kCard,
      shape: RoundedRectangleBorder(
        side: const BorderSide(color: kBorder),
        borderRadius: BorderRadius.circular(12),
      ),
      clipBehavior: Clip.antiAlias,
      child: Semantics(
        button: true,
        child: InkWell(
          key: ValueKey('tool-group-${group.name}'),
          onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(
            settings:
                RouteSettings(name: 'tool:${toolGroupNavigationId(group)}'),
            builder: (_) => ToolGroupScreen(group: group),
          )),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
            child: Row(children: [
              _IconBox(icon: tools.first.icon, color: accent),
              const SizedBox(width: 14),
              Expanded(
                  child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(group.title(context),
                      style: Theme.of(context).textTheme.titleMedium),
                  const SizedBox(height: 4),
                  Text(examples, style: Theme.of(context).textTheme.bodySmall),
                ],
              )),
              const SizedBox(width: 6),
              const Icon(Icons.chevron_right, color: kTextMut, size: 20),
            ]),
          ),
        ),
      ),
    );
  }
}

/// Remembers the selected row when a fitter turns the phone inside a tool.
/// Groups are short and the rows stay mounted in either column arrangement.
class ToolGroupScreen extends StatefulWidget {
  final ToolGroup group;
  const ToolGroupScreen({super.key, required this.group});

  @override
  State<ToolGroupScreen> createState() => _ToolGroupScreenState();
}

class _ToolGroupScreenState extends State<ToolGroupScreen> {
  final _anchors = <String, GlobalKey>{};

  Future<void> _open(ToolSpec tool) async {
    await openTool(context, tool);
    if (!mounted) return;
    final row = _anchors[tool.id]?.currentContext;
    if (row == null || !row.mounted) return;
    await Scrollable.ensureVisible(row,
        alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd);
    if (!row.mounted) return;
    await Scrollable.ensureVisible(row,
        alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtStart);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: workshopAppBar(context, title: Text(widget.group.title(context))),
        body: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1040),
            child: LayoutBuilder(builder: (context, constraints) {
              final rows = [
                for (final tool in toolsInGroup(widget.group))
                  ToolRow(
                    key: _anchors.putIfAbsent(tool.id, () => GlobalKey()),
                    tool: tool,
                    onOpen: () => _open(tool),
                  ),
              ];
              return ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  if (constraints.maxWidth >= 700)
                    TwoColumnTiles(gap: 12, children: rows)
                  else
                    Column(children: rows),
                ],
              );
            }),
          ),
        ),
      );
}
