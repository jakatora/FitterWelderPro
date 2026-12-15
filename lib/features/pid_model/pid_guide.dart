import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../i18n/app_language.dart';
import '../../widgets/workshop_app_bar.dart';
import 'pid_info.dart';

const _sources = {
  'isa': (
    'ISA 5.1',
    'https://www.isa.org/standards-and-publications/isa-standards/isa-standards-committees/isa5-1'
  ),
  'doe': (
    'DOE · Engineering Symbology, Prints, and Drawings',
    'https://www.energy.gov/sites/default/files/2026-04/DOE-HDBK-1016-93_VOL1.pdf'
  ),
  'iso': ('ISO 10628-2', 'https://www.iso.org/standard/51841.html'),
  'course': (
    'ISA FG15 · Developing and Applying Standard Instrumentation and Control Documentation',
    'https://www.isa.org/training/course-description/fg15'
  ),
  'danfoss': (
    'Danfoss · EVRB 032F3282',
    'https://designcenter.danfoss.com/products/climate-solutions-for-cooling/valves/solenoid-valves/solenoid-valves-ammonia-and-fluorinated-refrigerants/evrb/p/032F3282'
  ),
};

class GuideEntry {
  GuideEntry(Map<String, dynamic> row)
      : group = row['group'] as String,
        labels = List<String>.from(row['labels'] as List),
        source = row['source'] as String,
        image = row['image'] as String?,
        bodyPl = row['bodyPl'] as String,
        bodyEn = row['bodyEn'] as String,
        namePl = row['titlePl'] as String?,
        nameEn = row['titleEn'] as String?;
  final String group, source, bodyPl, bodyEn;
  final List<String> labels;
  final String? namePl, nameEn, image;
  String get original => labels.join(' ');
  String title(bool pl) =>
      (pl ? namePl : nameEn) ??
      labels.map((v) => translatePid(v, pl) ?? v).join(' · ');
  String body(bool pl) => pl ? bodyPl : bodyEn;
  bool matches(String input) {
    final query = foldGuide(input).trim();
    return query.isEmpty ||
        foldGuide(
                [original, title(true), title(false), bodyPl, bodyEn].join(' '))
            .contains(query);
  }

  static Future<List<GuideEntry>>? _cache;
  static List<GuideEntry>? _ready;
  static Future<List<GuideEntry>> load() =>
      _ready != null ? Future.value(_ready!) : (_cache ??= _read());
  static Future<List<GuideEntry>> _read() async {
    try {
      final rows = jsonDecode(
          await rootBundle.loadString('assets/pid/guide/entries.json')) as List;
      return _ready =
          rows.map((r) => GuideEntry(r as Map<String, dynamic>)).toList();
    } catch (_) {
      _cache = null;
      rethrow;
    }
  }
}

String foldGuide(String s) {
  var out = s.toLowerCase();
  const from = 'ąćęłńóśźżäöüß';
  const to = ['a', 'c', 'e', 'l', 'n', 'o', 's', 'z', 'z', 'a', 'o', 'u', 'ss'];
  for (var i = 0; i < from.length; i++) {
    out = out.replaceAll(from[i], to[i]);
  }
  return out;
}

/// Only complete instrument tags receive letter-based explanations. For other
/// drawings, project-specific reference numbers cannot identify equipment.
GuideEntry? guideForMark(String raw, List<GuideEntry> entries) {
  final label = raw.trim();
  final tag =
      RegExp(r'^([A-Za-z]{1,5})(?:\s*[- ]?\s*\d+(?:[.-]\d+)*[A-Za-z]?)?$')
          .firstMatch(label);
  // P-101 can be an equipment identifier. Only a separate, verified equipment
  // record can disambiguate it; bare P explains both conventions.
  if (tag?[1]?.toUpperCase() == 'P' && label.toUpperCase() != 'P') return null;
  for (final entry in entries) {
    if (entry.group == 'instrument' &&
        tag != null &&
        entry.original.split(' / ').contains(tag[1]!.toUpperCase())) {
      return entry;
    }
    if (entry.source == 'legend' &&
        foldGuide(entry.original) == foldGuide(label)) {
      return entry;
    }
    if (entry.original.startsWith('EVRB') &&
        RegExp(r'^EVRB(?:\s|$)', caseSensitive: false).hasMatch(label)) {
      return entry;
    }
    if (entry.original == 'DN' &&
        RegExp(r'^DN\s*\d+$', caseSensitive: false).hasMatch(label)) {
      return entry;
    }
  }
  return null;
}

/// Type-level explanations stay separate from a manufacturer's part number.
GuideEntry? guideForPart(PidInfo? info, List<GuideEntry> entries) {
  if (info == null || info.source == PidSource.candidate) return null;
  final name = switch (info.kind) {
    PidKind.pump => 'Pumpe allg.',
    PidKind.fan => 'Ventilator',
    PidKind.plateExchanger => 'Platten-Wärmeaustauscher',
    PidKind.tubeExchanger => 'Rohrbündel-Wärmeaustauscher',
    PidKind.oilSeparator => 'Ölabscheider',
    PidKind.screwCompressor => 'Schraubenverdichter',
    PidKind.reducer => 'Reduzierung',
    PidKind.evrb => 'EVRB · 032F3282',
    PidKind.valve => switch (info.displayedValve) {
        ValveType.ball => 'Kugelhahn',
        ValveType.check => 'Rückschlagventil',
        ValveType.safety => 'Sicherheitsventil',
        _ => '',
      },
    _ => '',
  };
  return entries.where((e) => e.original == name).firstOrNull;
}

class PidGuidePage extends StatefulWidget {
  const PidGuidePage({super.key, this.initialQuery = ''});
  final String initialQuery;
  @override
  State<PidGuidePage> createState() => _PidGuidePageState();
}

class _PidGuidePageState extends State<PidGuidePage> {
  late final text = TextEditingController(text: widget.initialQuery);
  late Future<List<GuideEntry>> data = GuideEntry.load();
  int tab = 0;
  @override
  void dispose() {
    text.dispose();
    super.dispose();
  }

  String tr(String pl, String en) => context.tr(pl: pl, en: en);

  Future<void> openSource(String key) async {
    bool opened = false;
    try {
      opened = await launchUrl(Uri.parse(_sources[key]!.$2),
          mode: LaunchMode.externalApplication);
    } catch (_) {}
    if (!opened && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(tr('Nie udało się otworzyć źródła.',
              'Could not open this source.'))));
    }
  }

  @override
  Widget build(BuildContext context) {
    final pl = context.language == AppLanguage.pl;
    final groups = {
      'instrument': tr('Aparatura i litery', 'Instruments and letters'),
      'valves': tr('Armatura', 'Valves and fittings'),
      'equipment': tr('Urządzenia', 'Equipment'),
      'lines': tr('Linie i opisy projektu', 'Line and project markings'),
      'drives': tr('Napędy', 'Actuators'),
      'joints': tr('Połączenia', 'Connections'),
      'misc': tr('Znaki dodatkowe', 'Other symbols'),
    };
    return Scaffold(
        appBar: workshopAppBar(context,
            title: Text(tr('Oznaczenia P&ID', 'P&ID symbols'))),
        body: SafeArea(
            child: Align(
                alignment: Alignment.topCenter,
                child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 760),
                    child:
                        ListView(padding: const EdgeInsets.all(16), children: [
                      Wrap(spacing: 8, children: [
                        for (final (i, label) in [
                          tr('Słownik', 'Dictionary'),
                          tr('Jak czytać', 'How to read'),
                          tr('Źródła i kurs', 'Sources and course')
                        ].indexed)
                          ChoiceChip(
                              label: Text(label),
                              selected: i == tab,
                              onSelected: (_) => setState(() => tab = i))
                      ]),
                      const SizedBox(height: 12),
                      if (tab == 0) ...[
                        TextField(
                            controller: text,
                            onChanged: (_) => setState(() {}),
                            decoration: InputDecoration(
                                prefixIcon: const Icon(Icons.search),
                                labelText: MediaQuery.sizeOf(context).width < 380
                                    ? tr('Symbol lub nazwa', 'Symbol or name')
                                    : tr('Symbol, nazwa lub skrót', 'Symbol, name or tag'),
                                hintText: 'PIC, DN, Kugelhahn',
                                suffixIcon: text.text.isEmpty
                                    ? null
                                    : IconButton(
                                        tooltip: tr('Wyczyść', 'Clear'),
                                        icon: const Icon(Icons.close),
                                        onPressed: () =>
                                            setState(text.clear)))),
                        const SizedBox(height: 10),
                        FutureBuilder<List<GuideEntry>>(
                            future: data,
                            builder: (ctx, snap) {
                              if (snap.hasError) {
                                return TextButton(
                                    onPressed: () => setState(
                                        () => data = GuideEntry.load()),
                                    child: Text(tr('Ponów odczyt słownika',
                                        'Retry loading the guide')));
                              }
                              if (!snap.hasData) {
                                return const LinearProgressIndicator();
                              }
                              final all = snap.data!;
                              final exact = guideForMark(text.text, all);
                              final rows = exact == null
                                  ? all.where((e) => e.matches(text.text)).toList()
                                  : [exact];
                              if (rows.isEmpty) {
                                return Padding(
                                    padding: const EdgeInsets.all(12),
                                    child: Text(tr(
                                        'Brak wpisu. Sprawdź pełny opis w legendzie projektu.',
                                        'No entry found. Check the full mark in the project legend.')));
                              }
                              return Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    for (final group in groups.entries)
                                      if (rows.any((e) => e.group == group.key))
                                        ExpansionTile(
                                            key: ValueKey((
                                              group.key,
                                              text.text.trim().isNotEmpty
                                            )),
                                            title: Text(group.value),
                                            initiallyExpanded:
                                                text.text.trim().isNotEmpty ||
                                                    group.key == 'instrument',
                                            children: [
                                              for (final e in rows.where(
                                                  (r) => r.group == group.key))
                                                ExpansionTile(
                                                    key: ValueKey((e.original, e == exact)),
                                                    initiallyExpanded: e == exact,
                                                    title: Text(e.title(pl)),
                                                    subtitle: Text(e.original),
                                                    leading: e.image == null
                                                        ? null
                                                        : Image.asset(
                                                            'assets/pid/guide/${e.image}',
                                                            width: 54,
                                                            height: 42,
                                                            fit:
                                                                BoxFit.contain),
                                                    childrenPadding:
                                                        const EdgeInsets
                                                            .fromLTRB(
                                                            16, 0, 16, 14),
                                                    expandedCrossAxisAlignment:
                                                        CrossAxisAlignment
                                                            .start,
                                                    children: [
                                                      Text(e.body(pl)),
                                                      const SizedBox(height: 6),
                                                      if (_sources.containsKey(
                                                          e.source))
                                                        TextButton(
                                                            onPressed: () =>
                                                                openSource(
                                                                    e.source),
                                                            child: Text(_sources[
                                                                    e.source]!
                                                                .$1))
                                                      else
                                                        Text(
                                                            e.source == 'legend'
                                                                ? tr(
                                                                    'Przykład z niemieckiej legendy R&I',
                                                                    'Example from the German R&I legend')
                                                                : tr(
                                                                    'Przykład projektowy',
                                                                    'Project example'),
                                                            style: Theme.of(
                                                                    context)
                                                                .textTheme
                                                                .bodySmall)
                                                    ])
                                            ])
                                  ]);
                            })
                      ] else if (tab == 1) ...[
                        for (final item in [
                          (
                            tr('Zacznij od legendy', 'Start with the legend'),
                            tr('Sprawdź numer arkusza, rewizję i legendę projektu. Ustal, jak oznaczono medium, sygnały, skrzyżowania i węzły.',
                                'Check the sheet, revision and project legend. Identify how media, signals, crossings and junctions are drawn.')
                          ),
                          (
                            tr('Prześledź jedną linię', 'Follow one line'),
                            tr('Zacznij od króćca urządzenia. Idź po tej samej linii do zaworu lub następnego króćca. Strzałka i odnośnik pomogą odnaleźć kierunek i dalszy arkusz.',
                                'Start at an equipment nozzle. Follow its line to the next valve or nozzle. Use arrows and off-page references for direction and continuation.')
                          ),
                          (
                            tr('Odczytaj pełny tag', 'Read the entire tag'),
                            tr('W PIC pierwsza litera oznacza ciśnienie, druga wskazanie, trzecia regulację. Numer odsyła do wykazu aparatury. Samo P przy urządzeniu wymaga legendy.',
                                'In PIC, the letters indicate pressure, indication and control. Look up the number in the instrument index. A stand-alone P at equipment needs the project legend.')
                          ),
                          (
                            tr('Sprawdź dane do montażu',
                                'Check installation data'),
                            tr('P&ID pokazuje funkcje i połączenia. Po długości, rzędne i rzeczywiste położenie sięgnij do izometrii i planu montażowego.',
                                'P&IDs show functions and connections. Obtain lengths, elevations and physical positions from isometrics and arrangement drawings.')
                          )
                        ])
                          ListTile(
                              contentPadding:
                                  const EdgeInsets.symmetric(vertical: 6),
                              title: Text(item.$1),
                              subtitle: Text(item.$2))
                      ] else ...[
                        Text(tr(
                            'Materiały zewnętrzne w języku angielskim. Słownik działa offline.',
                            'External resources are in English. The dictionary works offline.')),
                        for (final source in _sources.entries)
                          ListTile(
                              contentPadding: EdgeInsets.zero,
                              title: Text(source.value.$1),
                              trailing: const Icon(Icons.open_in_new),
                              onTap: () => openSource(source.key))
                      ]
                    ])))));
  }
}
