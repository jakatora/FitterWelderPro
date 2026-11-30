// ignore_for_file: prefer_const_constructors

import '../widgets/workshop_app_bar.dart';
import 'dart:async';

import 'package:flutter/material.dart';

import '../widgets/workspace_body.dart';
import '../data/help_entries.dart';
import '../i18n/app_language.dart';
import '../services/help_search.dart';
import '../theme/app_theme.dart' show kMinTapTarget;

// Help v2 — searchable knowledge base for fitters and welders.
// Layout:
//   ┌────────────────────────────────────────────┐
//   │  AppBar: "Pomoc"                            │
//   ├────────────────────────────────────────────┤
//   │  [🔎 Szukaj: WPS, NACE, preheat...        ] │
//   ├────────────────────────────────────────────┤
//   │  [All] [TIG] [Materials] [PWHT] [NDT] ...   │ ← horizontal chips
//   ├────────────────────────────────────────────┤
//   │  Empty search → category cards              │
//   │  Active search → flat result list w/score  │
//   └────────────────────────────────────────────┘

const _kAccent = Color(0xFF2ECC71);

class HelpScreen extends StatefulWidget {
  const HelpScreen({super.key});

  @override
  State<HelpScreen> createState() => _HelpScreenState();
}

class _HelpScreenState extends State<HelpScreen> {
  final _searchCtrl = TextEditingController();
  final _searchFocus = FocusNode();
  Timer? _debounce;
  String _query = '';
  String? _categoryFilter;
  final _expandedEntries = <String>{};
  String? _openCategory;

  @override
  void dispose() {
    _debounce?.cancel();
    _searchCtrl.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  void _onSearchChanged(String value) {
    _debounce?.cancel();
    if (value.isEmpty) {
      setState(() => _query = '');
      return;
    }
    if (_query.isEmpty) setState(() {});
    _debounce = Timer(const Duration(milliseconds: 300), () {
      setState(() {
        _query = value;
      });
    });
  }

  void _toggleCategory(String? id) {
    setState(() {
      _categoryFilter = (_categoryFilter == id) ? null : id;
      _openCategory = _categoryFilter;
    });
  }

  void _toggleExpanded(String entryId) {
    setState(() {
      if (_expandedEntries.contains(entryId)) {
        _expandedEntries.remove(entryId);
      } else {
        _expandedEntries.add(entryId);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final actionColor = colors.brightness == Brightness.dark ? _kAccent : colors.primary;
    final lang = context.language;
    final results = _query.trim().isEmpty
        ? const <HelpSearchResult>[]
        : searchHelp(_query, lang, categoryFilter: _categoryFilter);

    final isSearching = _query.trim().isNotEmpty;
    final visibleCats = _categoryFilter == null
        ? kHelpCategories
        : kHelpCategories.where((c) => c.id == _categoryFilter).toList();

    return Scaffold(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      appBar: workshopAppBar(context,
        backgroundColor: colors.surface,
        title: Text(context.tr(pl: 'Pomoc', en: 'Help')),
        actions: [
          IconButton(
            icon: const Icon(Icons.info_outline),
            tooltip: context.tr(pl: 'O bazie wiedzy', en: 'About knowledge base'),
            onPressed: () => _showAbout(context),
          ),
        ],
      ),
      body: WorkspaceBody(maxWidth: 840, child: Column(
        children: [
          // ─── Search bar ─────────────────────────────────────────────────
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 12, 12, 8),
            child: TextField(
              controller: _searchCtrl,
              focusNode: _searchFocus,
              onChanged: _onSearchChanged,
              textInputAction: TextInputAction.search,
              style: TextStyle(color: colors.onSurface),
              decoration: InputDecoration(
                hintText: MediaQuery.textScalerOf(context).scale(14) > 21
                    ? context.tr(pl: 'Szukaj tematu', en: 'Search topics')
                    : context.tr(pl: 'Szukaj tematu, np. WPS lub podgrzewanie',
                        en: 'Search topics, e.g. WPS or preheating'),
                hintStyle: TextStyle(color: colors.onSurfaceVariant, fontSize: 14),
                prefixIcon: Icon(Icons.search, color: colors.onSurfaceVariant),
                suffixIcon: _searchCtrl.text.isNotEmpty
                    ? IconButton(
                        icon: Icon(Icons.close, color: colors.onSurfaceVariant),
                        tooltip: context.tr(pl: 'Wyczyść', en: 'Clear'),
                        onPressed: () {
                          _debounce?.cancel();
                          _searchCtrl.clear();
                          setState(() => _query = '');
                        },
                      )
                    : null,
                filled: true,
                fillColor: colors.surface,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide(color: colors.outlineVariant),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide(color: colors.outlineVariant),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide(color: actionColor, width: 1.5),
                ),
                contentPadding: const EdgeInsets.symmetric(vertical: 14),
              ),
            ),
          ),

          // ─── Filter chips (horizontal scroll) ───────────────────────────
          // Wysokość rzędu = cel dotyku 48 dp (wcześniej 38 dp — w rękawicy
          // nie do trafienia). Sama „pigułka" jest niższa i wyśrodkowana.
          SizedBox(
            height: kMinTapTarget,
            child: ListView(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              scrollDirection: Axis.horizontal,
              children: [
                _FilterChip(
                  key: const ValueKey('help-filter-all'),
                  label: context.tr(pl: 'Wszystko', en: 'All'),
                  active: _categoryFilter == null,
                  onTap: () => _toggleCategory(null),
                  count: kHelpCategories.fold<int>(
                      0, (sum, c) => sum + c.entries.length),
                ),
                ...kHelpCategories.map((cat) => _FilterChip(
                      key: ValueKey('help-filter-${cat.id}'),
                      label: cat.title(lang),
                      active: _categoryFilter == cat.id,
                      onTap: () => _toggleCategory(cat.id),
                      count: cat.entries.length,
                      accent: _helpAccent(context, cat),
                    )),
              ],
            ),
          ),

          // ─── Results / category tree ─────────────────────────────────────
          Expanded(
            child: isSearching
                ? _buildSearchResults(results, lang)
                : _buildCategoryTree(visibleCats, lang),
          ),
        ],
      )),
    );
  }

  // ─── Search results view ──────────────────────────────────────────────────
  Widget _buildSearchResults(List<HelpSearchResult> results, AppLanguage lang) {
    if (results.isEmpty) {
      return _EmptyState(
        icon: Icons.search_off,
        title: context.tr(
          pl: 'Brak wyników',
          en: 'No matches',
        ),
        subtitle: context.tr(
          pl: 'Spróbuj innych słów kluczowych (np. "wps", "purge", "torque").',
          en: 'Try different keywords (e.g. "wps", "purge", "torque").',
        ),
      );
    }
    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(12, 6, 12, 24),
      itemCount: results.length,
      itemBuilder: (context, i) {
        final r = results[i];
        final isExpanded = _expandedEntries.contains(r.entry.id);
        return _SearchResultCard(
          result: r,
          lang: lang,
          expanded: isExpanded,
          onTap: () => _toggleExpanded(r.entry.id),
        );
      },
    );
  }

  // ─── Category tree view (empty search) ────────────────────────────────────
  Widget _buildCategoryTree(List<HelpCategory> cats, AppLanguage lang) {
    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(12, 6, 12, 24),
      itemCount: cats.length,
      itemBuilder: (context, i) {
        final cat = cats[i];
        return _CategoryCard(
          category: cat,
          lang: lang,
          expanded: _openCategory == cat.id,
          onToggle: () => setState(() {
            _openCategory = _openCategory == cat.id ? null : cat.id;
          }),
          expandedEntries: _expandedEntries,
          onToggleEntry: _toggleExpanded,
        );
      },
    );
  }

  void _showAbout(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        backgroundColor: colors.surface,
        title: Text(
          context.tr(pl: 'O bazie wiedzy', en: 'About knowledge base'),
          style: TextStyle(color: colors.onSurface),
        ),
        content: Text(
          context.tr(
            pl: 'Baza zawiera ${kHelpCategories.fold<int>(0, (s, c) => s + c.entries.length)} tematów w ${kHelpCategories.length} kategoriach: '
                'spawanie TIG, materiały, NACE, PWHT, NDT, kody ASME/API, BHP. '
                'Każdy temat dwujęzyczny (PL/EN). '
                'Możesz szukać po nazwie, treści odpowiedzi lub słowie kluczowym.',
            en: 'Knowledge base: ${kHelpCategories.fold<int>(0, (s, c) => s + c.entries.length)} topics in ${kHelpCategories.length} categories: '
                'TIG welding, materials, NACE, PWHT, NDT, ASME/API codes, safety. '
                'Bilingual content (PL/EN). '
                'You can search by question, answer text or keyword.',
          ),
          style: TextStyle(color: colors.onSurfaceVariant, fontSize: 13, height: 1.5),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(context.tr(pl: 'OK', en: 'OK')),
          ),
        ],
      ),
    );
  }
}

// ════════════════════════════════════════════════════════════════════════════
// Filter chip — horizontal scrollable selector for categories.
// ════════════════════════════════════════════════════════════════════════════
class _FilterChip extends StatelessWidget {
  final String label;
  final bool active;
  final VoidCallback onTap;
  final int count;
  final Color? accent;

  const _FilterChip({
    super.key,
    required this.label,
    required this.active,
    required this.onTap,
    required this.count,
    this.accent,
  });

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final actionColor = colors.brightness == Brightness.dark ? _kAccent : colors.primary;
    final color = accent ?? actionColor;
    // Czytnik ekranu: „przycisk, wybrany, <kategoria>, <liczba>". Cały
    // wiersz 48 dp jest celem dotyku, pigułka ma 38 dp dla wyglądu.
    return Padding(
      padding: const EdgeInsets.only(right: 8),
      child: Semantics(
        button: true,
        selected: active,
        label: '$label, $count',
        excludeSemantics: true,
        onTap: onTap,
        child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(20),
        child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: kMinTapTarget),
        child: Center(
        child: Container(
          height: 38,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 0),
          decoration: BoxDecoration(
            color: active ? color.withValues(alpha: 0.18) : colors.surface,
            borderRadius: BorderRadius.circular(20),
            border: Border.all(
              color: active ? color : colors.outlineVariant,
              width: active ? 1.5 : 1,
            ),
          ),
          alignment: Alignment.center,
          child: Row(
            children: [
              Text(
                label,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: active ? FontWeight.w700 : FontWeight.w500,
                  color: active ? colors.onSurface : colors.onSurfaceVariant,
                ),
              ),
              const SizedBox(width: 6),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: (active ? color : colors.outlineVariant).withValues(alpha: 0.25),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  '$count',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: active ? colors.onSurface : colors.onSurfaceVariant,
                  ),
                ),
              ),
            ],
          ),
        ),
        ),
        ),
        ),
      ),
    );
  }
}

// ════════════════════════════════════════════════════════════════════════════
// Category card — used when search is empty. Renders the category header +
// all its entries as expandable rows.
// ════════════════════════════════════════════════════════════════════════════
class _CategoryCard extends StatelessWidget {
  final HelpCategory category;
  final AppLanguage lang;
  final bool expanded;
  final VoidCallback onToggle;
  final Set<String> expandedEntries;
  final void Function(String) onToggleEntry;

  const _CategoryCard({
    required this.category,
    required this.lang,
    required this.expanded,
    required this.onToggle,
    required this.expandedEntries,
    required this.onToggleEntry,
  });

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final accent = _helpAccent(context, category);
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            expanded: expanded,
            button: true,
            child: ListTile(
              key: ValueKey('help-category-${category.id}'),
              onTap: onToggle,
              contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
              leading: DecoratedBox(
                decoration: BoxDecoration(color: accent.withValues(alpha: .12), borderRadius: BorderRadius.circular(10)),
                child: Padding(padding: const EdgeInsets.all(9), child: Icon(category.icon, color: accent)),
              ),
              title: Text(category.title(lang), style: TextStyle(fontSize: 16, color: colors.onSurface, fontWeight: FontWeight.w700)),
              subtitle: Text(category.subtitle(lang), style: TextStyle(color: colors.onSurfaceVariant, fontSize: 13)),
              trailing: Icon(expanded ? Icons.expand_less : Icons.expand_more),
            ),
          ),
          if (expanded)
            for (final entry in category.entries)
              _EntryRow(
                entry: entry,
                lang: lang,
                expanded: expandedEntries.contains(entry.id),
                onTap: () => onToggleEntry(entry.id),
                accent: accent,
              ),
        ],
      ),
    );
  }
}

Color _helpAccent(BuildContext context, HelpCategory category) {
  final colors = Theme.of(context).colorScheme;
  return colors.brightness == Brightness.dark
      ? Color.alphaBlend(Colors.white.withValues(alpha: .35), Color(category.accentArgb))
      : Color.alphaBlend(Colors.black.withValues(alpha: .55), Color(category.accentArgb));
}

class _EntryRow extends StatelessWidget {
  final HelpEntry entry;
  final AppLanguage lang;
  final bool expanded;
  final VoidCallback onTap;
  final Color accent;
  final List<String> matchedTerms;

  const _EntryRow({
    required this.entry,
    required this.lang,
    required this.expanded,
    required this.onTap,
    required this.accent,
    this.matchedTerms = const [],
  });

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          padding: const EdgeInsets.fromLTRB(14, 12, 12, 12),
          decoration: BoxDecoration(
            border: Border(
              top: BorderSide(color: colors.outlineVariant.withValues(alpha: 0.5)),
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: _HighlightedText(
                      text: entry.question(lang),
                      terms: matchedTerms,
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                        color: expanded ? accent : colors.onSurface,
                      ),
                      highlightColor: accent,
                    ),
                  ),
                  const SizedBox(width: 8),
                  AnimatedRotation(
                    turns: expanded ? 0.5 : 0,
                    duration: const Duration(milliseconds: 180),
                    child: Icon(
                      Icons.keyboard_arrow_down,
                      color: expanded ? accent : colors.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
              if (expanded) ...[
                const SizedBox(height: 10),
                _HighlightedText(
                  text: entry.answer(lang),
                  terms: matchedTerms,
                  style: TextStyle(
                    fontSize: 15,
                    color: colors.onSurfaceVariant,
                    height: 1.5,
                  ),
                  highlightColor: accent,
                ),
                if (entry.tags.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: entry.tags
                        .map((tag) => Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 8, vertical: 3),
                              decoration: BoxDecoration(
                                color: accent.withValues(alpha: 0.10),
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: Text(
                                '#$tag',
                                style: TextStyle(
                                  fontSize: 12,
                                  color: accent,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ))
                        .toList(),
                  ),
                ],
              ],
            ],
          ),
        ),
      ),
    );
  }
}

// ════════════════════════════════════════════════════════════════════════════
// Search result card — flat list when user types into search. Shows the
// category badge so the user knows where the entry lives in the tree.
// ════════════════════════════════════════════════════════════════════════════
class _SearchResultCard extends StatelessWidget {
  final HelpSearchResult result;
  final AppLanguage lang;
  final bool expanded;
  final VoidCallback onTap;

  const _SearchResultCard({
    required this.result,
    required this.lang,
    required this.expanded,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final accent = _helpAccent(context, result.category);
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: colors.outlineVariant),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Category badge on top
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 10, 14, 0),
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: accent.withValues(alpha: 0.15),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(result.category.icon, size: 12, color: accent),
                    const SizedBox(width: 4),
                    Flexible(child: Text(result.category.title(lang), style: TextStyle(
                      fontSize: 11, fontWeight: FontWeight.w700, color: colors.onSurface,
                    ))),
                  ],
                ),
              ),
            ),
          ),
          _EntryRow(
            entry: result.entry,
            lang: lang,
            expanded: expanded,
            onTap: onTap,
            accent: accent,
            matchedTerms: result.matchedTerms,
          ),
        ],
      ),
    );
  }
}

// ════════════════════════════════════════════════════════════════════════════
// Highlight matched terms in body text. Case-insensitive, accent-folded.
// ════════════════════════════════════════════════════════════════════════════
class _HighlightedText extends StatelessWidget {
  static final _bold = RegExp(r'\*\*(.+?)\*\*');
  final String text;
  final List<String> terms;
  final TextStyle style;
  final Color highlightColor;

  const _HighlightedText({
    required this.text,
    required this.terms,
    required this.style,
    required this.highlightColor,
  });

  @override
  Widget build(BuildContext context) {
    if (terms.isEmpty && !text.contains('**')) return Text(text, style: style);
    final spans = <InlineSpan>[];
    final emphasisStyle = TextStyle(
      color: Theme.of(context).colorScheme.onSurface,
      fontWeight: FontWeight.w800,
      backgroundColor: highlightColor.withValues(alpha: .15),
    );
    void addPart(String part, {bool bold = false}) {
      if (part.isEmpty) return;
      final section = <InlineSpan>[];
      var cursor = 0;
      for (final range in helpHighlights(part, terms)) {
        if (range.start > cursor) section.add(TextSpan(text: part.substring(cursor, range.start)));
        section.add(TextSpan(text: part.substring(range.start, range.end), style: emphasisStyle));
        cursor = range.end;
      }
      if (cursor < part.length) section.add(TextSpan(text: part.substring(cursor)));
      spans.add(TextSpan(
        style: bold ? const TextStyle(fontWeight: FontWeight.w700) : null,
        children: section,
      ));
    }
    var end = 0;
    for (final match in _bold.allMatches(text)) {
      addPart(text.substring(end, match.start));
      addPart(match[1]!, bold: true);
      end = match.end;
    }
    addPart(text.substring(end));
    return Text.rich(TextSpan(children: spans), style: style);
  }
}

// ════════════════════════════════════════════════════════════════════════════
// Empty state (no search matches).
// ════════════════════════════════════════════════════════════════════════════
class _EmptyState extends StatelessWidget {
  final IconData icon;
  final String title;
  final String subtitle;
  const _EmptyState(
      {required this.icon, required this.title, required this.subtitle});

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 56, color: colors.onSurfaceVariant),
            const SizedBox(height: 16),
            Text(
              title,
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w700,
                color: colors.onSurface,
              ),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 8),
            Text(
              subtitle,
              style: TextStyle(fontSize: 13, color: colors.onSurfaceVariant),
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    );
  }
}
