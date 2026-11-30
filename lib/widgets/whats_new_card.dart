// „Nowe w aplikacji” — karta na ekranie głównym po aktualizacji: otwiera
// listę narzędzi z tej wersji. Zamknięta raz — nie
// wraca (klucz w SharedPreferences z numerem fali nowości). Wpisy żyją
// w rejestrze narzędzi; nieznane / ukryte flagą są pomijane.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../i18n/app_language.dart';
import 'tool_registry.dart';

/// Klucz zamknięcia karty — nowa fala nowości = nowy klucz.
const String kWhatsNewSeenKey = 'whats_new_seen_2026_10';

/// Narzędzia z tej fali, w kolejności pokazywania.
const List<String> kWhatsNewToolIds = [
  'weld_quotes',
  'hourly_rate',
  'piecework',
  'filler_selector',
  'pwht_planner',
  'cooling_time',
  'fillet_strength',
  'power_source',
  'distortion',
  'iso5817',
  'weld_symbols',
  'work_progress',
  'weld_defects',
  'ndt_plan',
  'qualification_range',
  'welder_exam',
  'shade',
  'interpass',
  'pass_plan',
  'weather_check',
  'hot_work',
  'confined_space',
  'fume',
  'rigging',
  'grinding',
  'electrode_exposure',
  'ferrite_pmi',
  'hardness',
  'instruments',
  'spool_check',
  'flange_check',
  'bolt_kit',
  'mitre_bend',
  'tube_bending',
  'cone_layout',
  'glossary',
  'steel_weight',
];

class WhatsNewCard extends StatefulWidget {
  const WhatsNewCard({super.key});

  @override
  State<WhatsNewCard> createState() => _WhatsNewCardState();
}

class _WhatsNewCardState extends State<WhatsNewCard> {
  /// `null` = jeszcze nie wiemy (nic nie rysujemy, żeby nie mignęło).
  bool? _seen;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    var seen = false;
    try {
      final prefs = await SharedPreferences.getInstance();
      seen = prefs.getBool(kWhatsNewSeenKey) ?? false;
    } catch (_) {
      seen = false;
    }
    if (mounted) setState(() => _seen = seen);
  }

  Future<void> _dismiss() async {
    setState(() => _seen = true);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(kWhatsNewSeenKey, true);
    } catch (_) {
      // Najwyżej pokaże się jeszcze raz po restarcie.
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_seen != false) return const SizedBox.shrink();
    final tools = resolveTools(kWhatsNewToolIds);
    if (tools.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
      child: Card(
        key: const ValueKey('whats-new'),
        child: ListTile(
          leading: const Icon(Icons.new_releases_outlined),
          title: Text(context.tr(pl: 'Nowe narzędzia', en: 'New tools')),
          onTap: () => _showTools(tools),
          trailing: IconButton(
            key: const ValueKey('whats-new-close'),
            tooltip: context.tr(
                pl: 'Ukryj na ekranie głównym', en: 'Hide from home'),
            icon: const Icon(Icons.close),
            onPressed: _dismiss,
          ),
        ),
      ),
    );
  }

  Future<void> _showTools(List<ToolSpec> tools) async {
    final tool = await showModalBottomSheet<ToolSpec>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      constraints: const BoxConstraints(maxWidth: 720),
      builder: (sheetContext) => FractionallySizedBox(
        heightFactor: 0.75,
        child: Column(children: [
          ListTile(
            title: Text(context.tr(pl: 'Nowe narzędzia', en: 'New tools'),
                style: Theme.of(context).textTheme.titleLarge),
            trailing: IconButton(
              tooltip: context.tr(pl: 'Zamknij', en: 'Close'),
              icon: const Icon(Icons.close),
              onPressed: () => Navigator.pop(sheetContext),
            ),
          ),
          const Divider(),
          Expanded(
              child: ListView.builder(
            itemCount: tools.length,
            itemBuilder: (_, index) {
              final item = tools[index];
              return ListTile(
                key: ValueKey('whats-new-${item.id}'),
                leading: Icon(item.icon, color: item.color),
                title: Text(item.title(context)),
                subtitle: Text(item.subtitle(context)),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => Navigator.pop(sheetContext, item),
              );
            },
          )),
        ]),
      ),
    );
    if (mounted && tool != null) await openTool(context, tool);
  }
}
