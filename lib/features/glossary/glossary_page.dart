// Słownik spawalniczy PL · EN · DE · NL · NO — offline.
//
// Monter za granicą wpisuje słowo w dowolnym języku (bez polskich, niemieckich
// i norweskich znaków), numer niezgodności ISO 6520-1 („5011”) albo procesu
// ISO 4063 („135”) i od razu widzi polski termin oraz tłumaczenie na swój
// „język docelowy” (DE/NL/NO/EN/PL, zapamiętany). Rozwinięcie pokazuje wszystkie
// pięć języków, definicję i numer normy; każde tłumaczenie można skopiować.
// „Pokaż rozmówcy” daje pełny ekran z ogromnym napisem — telefon podaje się
// Niemcowi czy Norwegowi, a przycisk / dwuklik obraca napis o 180°.
//
// Dane: lib/data/welding_glossary.dart, wyszukiwarka: lib/domain/glossary/.

import '../../widgets/workshop_app_bar.dart';
import 'dart:async';

import 'package:flutter/material.dart';
import '../../widgets/workspace_body.dart';
import '../../utils/clipboard_helper.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../data/welding_glossary.dart';

import '../../domain/glossary/glossary.dart';
import '../../i18n/app_language.dart';
import '../../theme/app_theme.dart';
import '../../utils/haptic.dart';

class GlossaryPage extends StatefulWidget {
  const GlossaryPage({super.key});

  /// Wybrany „mój język docelowy” (nazwa [GlossaryLang]).
  static const String targetPrefsKey = 'glossary_target_lang_v1';

  /// Identyfikatory ulubionych terminów.
  static const String favoritesPrefsKey = 'glossary_favorites_v1';

  @override
  State<GlossaryPage> createState() => _GlossaryPageState();
}

class _GlossaryPageState extends State<GlossaryPage> {
  final _search = TextEditingController();
  final _list = ScrollController();
  String _lastQuery = '';

  GlossaryLang _target = GlossaryLang.de;
  GlossaryCategory? _category;
  bool _onlyFavorites = false;
  final Set<String> _favorites = <String>{};
  final Set<String> _expanded = <String>{};

  @override
  void initState() {
    super.initState();
    _search.addListener(_onQuery);
    unawaited(_syncPreferences());
  }

  @override
  void dispose() {
    _search.removeListener(_onQuery);
    _search.dispose();
    _list.dispose();
    super.dispose();
  }

  void _onQuery() {
    if (!mounted || _search.text == _lastQuery) return;
    _lastQuery = _search.text;
    _scrollToTop();
    setState(() {});
  }

  /// Nowe zapytanie / filtr — wyniki od góry, nie od starego przewinięcia.
  void _scrollToTop() {
    if (_list.hasClients) _list.jumpTo(0);
  }

  // Na wolnym urządzeniu można wybrać język i gwiazdkę przed odczytem.
  // Scalaj tylko dotknięte wpisy, żeby nie zgubić starszych ulubionych.
  bool _loaded = false;
  bool _busy = false;
  bool _failed = false;
  bool _targetChanged = false;
  final _changedFavorites = <String>{};

  Future<void> _syncPreferences() async {
    if (_busy) return;
    _busy = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      if (!_loaded) {
        final saved =
            GlossaryLang.parse(prefs.getString(GlossaryPage.targetPrefsKey));
        final favorites =
            prefs.getStringList(GlossaryPage.favoritesPrefsKey) ?? const [];
        if (!_targetChanged &&
            saved != null &&
            GlossaryLang.targets.contains(saved)) {
          _target = saved;
        }
        _favorites
            .addAll(favorites.where((id) => !_changedFavorites.contains(id)));
        _loaded = true;
        if (mounted) setState(() {});
      }
      while (_targetChanged || _changedFavorites.isNotEmpty) {
        if (_targetChanged) {
          final target = _target;
          if (!await prefs.setString(
              GlossaryPage.targetPrefsKey, target.name)) {
            throw StateError('target');
          }
          _targetChanged = _target != target;
        }
        if (_changedFavorites.isNotEmpty) {
          final snapshot = _favorites.toList()..sort();
          if (!await prefs.setStringList(
              GlossaryPage.favoritesPrefsKey, snapshot)) {
            throw StateError('favorites');
          }
          final savedIds = snapshot.toSet();
          _changedFavorites.removeWhere(
              (id) => savedIds.contains(id) == _favorites.contains(id));
        }
      }
      if (mounted && _failed) setState(() => _failed = false);
    } catch (e) {
      debugPrint('glossary preferences failed: $e');
      if (mounted) setState(() => _failed = true);
    } finally {
      _busy = false;
    }
  }

  void _setTarget(GlossaryLang lang) {
    unawaited(Haptic.tap());
    setState(() {
      _target = lang;
      _targetChanged = true;
    });
    unawaited(_syncPreferences());
  }

  void _toggleFavorite(GlossaryTerm term) {
    unawaited(Haptic.tap());
    setState(() {
      if (!_favorites.remove(term.id)) _favorites.add(term.id);
      _changedFavorites.add(term.id);
    });
    unawaited(_syncPreferences());
  }

  void _toggleExpanded(GlossaryTerm term) {
    setState(() {
      if (!_expanded.remove(term.id)) _expanded.add(term.id);
    });
  }

  Future<void> _copy(String text) async {
    await copyToClipboard(context, text);
  }

  void _show(GlossaryTerm term) {
    FocusScope.of(context).unfocus();
    Navigator.of(context).push(MaterialPageRoute<void>(
      fullscreenDialog: true,
      builder: (_) => GlossaryShowView(term: term, initialLang: _target),
    ));
  }

  /// Język wiersza „źródłowego”: polski, a w angielskim interfejsie
  /// angielski — chyba że angielski jest już językiem docelowym.
  GlossaryLang _source(BuildContext context) => _target == GlossaryLang.pl ||
          (context.language == AppLanguage.en && _target != GlossaryLang.en)
      ? GlossaryLang.en
      : GlossaryLang.pl;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final results = weldingGlossaryIndex.search(
      _search.text,
      category: _category,
      onlyIds: _onlyFavorites ? _favorites : null,
    );
    final source = _source(context);

    return Scaffold(
      appBar: workshopAppBar(
        context,
        title: Text(
            context.tr(pl: 'Słownik spawalniczy', en: 'Welding dictionary')),
        actions: [
          IconButton(
            key: const ValueKey('glossary-fav-filter'),
            tooltip: _onlyFavorites
                ? context.tr(pl: 'Pokaż wszystko', en: 'Show all')
                : context.tr(pl: 'Tylko ulubione', en: 'Favourites only'),
            isSelected: _onlyFavorites,
            icon: Icon(_onlyFavorites ? Icons.star : Icons.star_border,
                color:
                    _onlyFavorites ? scheme.primary : scheme.onSurfaceVariant),
            onPressed: () {
              unawaited(Haptic.tap());
              _scrollToTop();
              setState(() {
                _onlyFavorites = !_onlyFavorites;
              });
            },
          ),
        ],
      ),
      body: WorkspaceBody(
          maxWidth: 900,
          child: LayoutBuilder(
            builder: (context, constraints) => Column(
              children: [
                ConstrainedBox(
                  // Na niskim ekranie (poziomo, klawiatura) nagłówek się przewija,
                  // zamiast wypychać listę poza ekran.
                  constraints:
                      BoxConstraints(maxHeight: constraints.maxHeight * 0.6),
                  child: SingleChildScrollView(
                    child: _header(context, results.length),
                  ),
                ),
                Expanded(
                  child: results.isEmpty
                      ? _empty(context)
                      : ListView.builder(
                          key: const ValueKey('glossary-list'),
                          controller: _list,
                          keyboardDismissBehavior:
                              ScrollViewKeyboardDismissBehavior.onDrag,
                          padding: EdgeInsets.fromLTRB(12, 4, 12,
                              24 + MediaQuery.viewPaddingOf(context).bottom),
                          itemCount: results.length,
                          itemBuilder: (context, i) {
                            final term = results[i];
                            return _TermCard(
                              key: ValueKey('glossary-term-${term.id}'),
                              term: term,
                              match: term.hiddenMatch(
                                  _search.text, source, _target),
                              source: source,
                              target: _target,
                              expanded: _expanded.contains(term.id),
                              favorite: _favorites.contains(term.id),
                              onToggle: () => _toggleExpanded(term),
                              onFavorite: () => _toggleFavorite(term),
                              onCopy: _copy,
                              onShow: () => _show(term),
                            );
                          },
                        ),
                ),
              ],
            ),
          )),
    );
  }

  Widget _header(BuildContext context, int count) {
    final scheme = Theme.of(context).colorScheme;
    final en = context.language == AppLanguage.en;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            key: const ValueKey('glossary-search'),
            controller: _search,
            textInputAction: TextInputAction.search,
            autocorrect: false,
            decoration: InputDecoration(
              prefixIcon: Icon(Icons.search, color: scheme.onSurfaceVariant),
              hintText:
                  context.tr(pl: 'Hasło lub kod ISO', en: 'Term or ISO code'),
              suffixIcon: _search.text.isEmpty
                  ? null
                  : IconButton(
                      key: const ValueKey('glossary-search-clear'),
                      tooltip: context.tr(pl: 'Wyczyść', en: 'Clear'),
                      icon: const Icon(Icons.close),
                      onPressed: _search.clear,
                    ),
            ),
          ),
          if (_failed)
            Material(
              color: scheme.errorContainer,
              borderRadius: BorderRadius.circular(12),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
                child: Column(
                  children: [
                    Text(
                      _loaded
                          ? context.tr(
                              pl: 'Nie udało się zapisać ustawień słownika.',
                              en: 'Could not save dictionary settings.')
                          : context.tr(
                              pl: 'Nie udało się odczytać ustawień słownika.',
                              en: 'Could not load dictionary settings.'),
                      style: TextStyle(color: scheme.onErrorContainer),
                    ),
                    TextButton(
                      key: const ValueKey('glossary-retry'),
                      onPressed: _syncPreferences,
                      style: TextButton.styleFrom(
                          foregroundColor: scheme.onErrorContainer),
                      child: Text(
                          context.tr(pl: 'Spróbuj ponownie', en: 'Try again')),
                    ),
                  ],
                ),
              ),
            ),
          const SizedBox(height: 8),
          Row(
            children: [
              if (MediaQuery.sizeOf(context).width >= 360) ...[
                Tooltip(
                  message: context.tr(
                      pl: 'Mój język docelowy', en: 'My target language'),
                  child: Icon(Icons.translate,
                      size: 22, color: scheme.onSurfaceVariant),
                ),
                const SizedBox(width: 10),
              ],
              Expanded(
                child: Wrap(
                  spacing: 6,
                  runSpacing: 0,
                  children: [
                    for (final lang in GlossaryLang.targets)
                      ChoiceChip(
                        labelPadding: EdgeInsets.zero,
                        padding: const EdgeInsets.symmetric(horizontal: 2),
                        key: ValueKey('glossary-target-${lang.name}'),
                        label: ConstrainedBox(
                          constraints: const BoxConstraints(minWidth: 44),
                          child: Text(lang.code, textAlign: TextAlign.center),
                        ),
                        tooltip: en ? lang.nameEn : lang.namePl,
                        selected: _target == lang,
                        showCheckmark: false,
                        selectedColor: kArc,
                        labelStyle: TextStyle(
                          color: _target == lang ? kOnArc : scheme.onSurface,
                          fontWeight: FontWeight.w700,
                        ),
                        onSelected: (_) => _setTarget(lang),
                      ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          SingleChildScrollView(
            key: const ValueKey('glossary-categories'),
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                _categoryChip(context, null),
                for (final c in GlossaryCategory.values)
                  _categoryChip(context, c),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.only(top: 2, bottom: 2),
            child: Text(
              _countLabel(context, count),
              key: const ValueKey('glossary-count'),
              style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 12),
            ),
          ),
        ],
      ),
    );
  }

  String _countLabel(BuildContext context, int count) {
    final base = context.tr(pl: 'Pozycji: $count', en: 'Entries: $count');
    if (!_onlyFavorites) return base;
    return '$base · ${context.tr(pl: 'tylko ulubione', en: 'favourites only')}';
  }

  Widget _categoryChip(BuildContext context, GlossaryCategory? c) {
    final scheme = Theme.of(context).colorScheme;
    final selected = _category == c;
    final label = c == null
        ? context.tr(pl: 'Wszystko', en: 'All')
        : context.tr(pl: c.titlePl, en: c.titleEn);
    return Padding(
      padding: const EdgeInsets.only(right: 6),
      child: ChoiceChip(
        key: ValueKey('glossary-cat-${c?.name ?? 'all'}'),
        avatar: Icon(_categoryIcon(c),
            size: 18, color: selected ? kOnArc : scheme.onSurfaceVariant),
        label: Text(label),
        selected: selected,
        showCheckmark: false,
        selectedColor: kArc,
        labelStyle: TextStyle(
          color: selected ? kOnArc : scheme.onSurface,
          fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
        ),
        onSelected: (_) {
          unawaited(Haptic.tap());
          _scrollToTop();
          setState(() {
            _category = c;
          });
        },
      ),
    );
  }

  Widget _empty(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final String text;
    if (_onlyFavorites && _favorites.isEmpty) {
      text = context.tr(
          pl: 'Nie masz jeszcze ulubionych. Dotknij gwiazdki przy terminie, '
              'żeby mieć go zawsze pod ręką.',
          en: 'No favourites yet. Tap the star next to a term to keep it '
              'at hand.');
    } else {
      text = context.tr(
          pl: 'Nic nie znaleziono. Wpisz fragment słowa w dowolnym z pięciu '
              'języków albo numer ISO (np. 5011, 135).',
          en: 'Nothing found. Type part of a word in any of the five '
              'languages or an ISO number (e.g. 5011, 135).');
    }
    return ListView(
      padding: const EdgeInsets.all(24),
      children: [
        Icon(Icons.search_off, size: 40, color: scheme.onSurfaceVariant),
        const SizedBox(height: 12),
        Text(
          text,
          key: const ValueKey('glossary-empty'),
          textAlign: TextAlign.center,
          style: TextStyle(
              color: scheme.onSurfaceVariant, fontSize: 14, height: 1.4),
        ),
        if (_onlyFavorites || _category != null)
          TextButton.icon(
            key: const ValueKey('glossary-reset-filters'),
            icon: const Icon(Icons.filter_alt_off_outlined),
            label: Text(context.tr(pl: 'Wyczyść filtry', en: 'Clear filters')),
            onPressed: () {
              FocusScope.of(context).unfocus();
              setState(() {
                _onlyFavorites = false;
                _category = null;
              });
            },
          ),
      ],
    );
  }
}

IconData _categoryIcon(GlossaryCategory? c) => switch (c) {
      null => Icons.apps,
      GlossaryCategory.process => Icons.bolt,
      GlossaryCategory.imperfection => Icons.report_problem_outlined,
      GlossaryCategory.joint => Icons.merge_type,
      GlossaryCategory.position => Icons.open_with,
      GlossaryCategory.material => Icons.inventory_2_outlined,
      GlossaryCategory.piping => Icons.plumbing,
      GlossaryCategory.testing => Icons.fact_check_outlined,
      GlossaryCategory.tools => Icons.handyman_outlined,
      GlossaryCategory.safety => Icons.health_and_safety_outlined,
      GlossaryCategory.phrase => Icons.forum_outlined,
    };

class _TermCard extends StatelessWidget {
  const _TermCard({
    super.key,
    required this.term,
    required this.source,
    required this.match,
    required this.target,
    required this.expanded,
    required this.favorite,
    required this.onToggle,
    required this.onFavorite,
    required this.onCopy,
    required this.onShow,
  });

  final GlossaryTerm term;
  final GlossaryLang source;
  final String? match;
  final GlossaryLang target;
  final bool expanded;
  final bool favorite;
  final VoidCallback onToggle;
  final VoidCallback onFavorite;
  final void Function(String text) onCopy;
  final VoidCallback onShow;

  @override
  Widget build(BuildContext context) {
    final en = context.language == AppLanguage.en;
    final tag = term.isoLabel ?? term.code;
    final scheme = Theme.of(context).colorScheme;
    final accent = scheme.primary;
    return Card(
      margin: const EdgeInsets.symmetric(vertical: 4),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            key: ValueKey('glossary-toggle-${term.id}'),
            onTap: onToggle,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(14, 4, 8, 4),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(children: [
                    Expanded(
                      child: Text(term.text(source),
                          style: TextStyle(
                            color: scheme.onSurface,
                            fontSize: 15,
                            fontWeight: FontWeight.w600,
                            height: 1.25,
                          )),
                    ),
                    IconButton(
                      key: ValueKey('glossary-copy-${term.id}-target'),
                      tooltip: en
                          ? 'Copy (${target.code})'
                          : 'Kopiuj (${target.code})',
                      icon: Icon(Icons.copy_rounded,
                          size: 20, color: scheme.onSurfaceVariant),
                      onPressed: () => onCopy(term.text(target)),
                    ),
                    IconButton(
                      key: ValueKey('glossary-fav-${term.id}'),
                      tooltip: favorite
                          ? context.tr(
                              pl: 'Usuń z ulubionych',
                              en: 'Remove from favourites')
                          : context.tr(
                              pl: 'Dodaj do ulubionych',
                              en: 'Add to favourites'),
                      icon: Icon(favorite ? Icons.star : Icons.star_border,
                          size: 22,
                          color: favorite ? accent : scheme.onSurfaceVariant),
                      onPressed: onFavorite,
                    ),
                  ]),
                  Text(
                    term.text(target),
                    key: ValueKey('glossary-target-text-${term.id}'),
                    style: TextStyle(
                        color: accent,
                        fontSize: 20,
                        fontWeight: FontWeight.w700,
                        height: 1.2),
                  ),
                  if (match != null && !expanded)
                    Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: Text(match!,
                          key: ValueKey('glossary-match-${term.id}'),
                          style: TextStyle(
                              color: scheme.onSurfaceVariant, fontSize: 14)),
                    ),
                  Row(children: [
                    Icon(expanded ? Icons.expand_less : Icons.expand_more,
                        color: scheme.onSurfaceVariant, size: 20),
                    const SizedBox(width: 4),
                    Expanded(
                      child: Text(
                          tag ??
                              context.tr(pl: 'Tłumaczenia', en: 'Translations'),
                          style: TextStyle(
                              color: scheme.onSurfaceVariant, fontSize: 12)),
                    ),
                    TextButton.icon(
                      key: ValueKey('glossary-present-${term.id}'),
                      onPressed: onShow,
                      icon: const Icon(Icons.open_in_full, size: 18),
                      label: Text(
                          MediaQuery.sizeOf(context).width >= 375 &&
                                  MediaQuery.textScalerOf(context).scale(14) <=
                                      17
                              ? context.tr(
                                  pl: 'Pokaż ${target.code}',
                                  en: 'Show ${target.code}')
                              : target.code,
                          semanticsLabel: context.tr(
                              pl: 'Pokaż rozmówcy w języku ${target.code}',
                              en: 'Show translation in ${target.code}')),
                      style:
                          TextButton.styleFrom(minimumSize: const Size(64, 48)),
                    ),
                  ]),
                ],
              ),
            ),
          ),
          if (expanded) _details(context, en),
        ],
      ),
    );
  }

  Widget _details(BuildContext context, bool en) {
    final scheme = Theme.of(context).colorScheme;
    final def = en ? (term.defEn ?? term.defPl) : (term.defPl ?? term.defEn);
    return Padding(
      key: ValueKey('glossary-details-${term.id}'),
      padding: const EdgeInsets.fromLTRB(14, 0, 4, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Divider(),
          const SizedBox(height: 4),
          for (final lang in GlossaryLang.values) _langRow(context, lang, en),
          if (def != null) ...[
            const SizedBox(height: 8),
            Padding(
              padding: const EdgeInsets.only(right: 10),
              child: Text(
                def,
                style: TextStyle(
                    color: scheme.onSurfaceVariant, fontSize: 13, height: 1.4),
              ),
            ),
          ],
          if (term.isoLabel != null && term.code != null) ...[
            const SizedBox(height: 6),
            Text(term.code!,
                style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 12)),
          ],
          const SizedBox(height: 10),
          Align(
            alignment: Alignment.centerLeft,
            child: OutlinedButton.icon(
              key: ValueKey('glossary-show-${term.id}'),
              onPressed: onShow,
              icon: const Icon(Icons.open_in_full),
              label: Text(context.tr(
                  pl: 'Pokaż rozmówcy', en: 'Show to the other person')),
            ),
          ),
        ],
      ),
    );
  }

  Widget _langRow(BuildContext context, GlossaryLang lang, bool en) {
    final scheme = Theme.of(context).colorScheme;
    final accent = scheme.primary;
    final text = term.text(lang);
    final syn = term.synonymsFor(lang);
    final isTarget = lang == target;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        SizedBox(
          width: 34,
          child: Text(
            lang.code,
            style: TextStyle(
              color: isTarget ? accent : scheme.onSurfaceVariant,
              fontWeight: FontWeight.w700,
              fontSize: 13,
            ),
          ),
        ),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  text,
                  style: TextStyle(
                    color: isTarget ? accent : scheme.onSurface,
                    fontSize: 15,
                    fontWeight: isTarget ? FontWeight.w700 : FontWeight.w500,
                  ),
                ),
                if (syn.isNotEmpty)
                  Text(
                    '${context.tr(pl: 'także', en: 'also')}: ${syn.join(', ')}',
                    style:
                        TextStyle(color: scheme.onSurfaceVariant, fontSize: 12),
                  ),
              ],
            ),
          ),
        ),
        IconButton(
          key: ValueKey('glossary-copy-${term.id}-${lang.name}'),
          tooltip: en ? 'Copy (${lang.code})' : 'Kopiuj (${lang.code})',
          icon: Icon(Icons.copy_rounded,
              size: 20, color: scheme.onSurfaceVariant),
          onPressed: () => onCopy(text),
        ),
      ],
    );
  }
}

/// Tryb „pokaż rozmówcy”: pełny ekran z ogromnym napisem w języku
/// docelowym. Przycisk lub dwuklik obraca napis o 180° (rozmówca stoi
/// naprzeciwko), przesunięcie w dół albo „Zamknij” wraca do listy.
class GlossaryShowView extends StatefulWidget {
  const GlossaryShowView({
    super.key,
    required this.term,
    this.initialLang = GlossaryLang.de,
  });

  final GlossaryTerm term;
  final GlossaryLang initialLang;

  @override
  State<GlossaryShowView> createState() => _GlossaryShowViewState();
}

class _GlossaryShowViewState extends State<GlossaryShowView> {
  late GlossaryLang _lang = widget.initialLang;
  bool _rotated = false;

  void _toggleRotation() {
    unawaited(Haptic.tap());
    setState(() => _rotated = !_rotated);
  }

  // Największy czytelny napis, który mieści się w całości. O ile to
  // możliwe zachowujemy całe słowa, także długie niemieckie złożenia.
  Widget _translation(BuildContext context, BoxConstraints size) {
    final text = widget.term.text(_lang);
    final style = DefaultTextStyle.of(context).style.copyWith(
          color: Colors.white,
          fontWeight: FontWeight.w800,
          height: 1.16,
        );
    final painter = TextPainter(
        textDirection: Directionality.of(context), textAlign: TextAlign.center);
    var low = 16, high = 88;
    while (low < high) {
      final mid = (low + high + 1) ~/ 2;
      painter.text =
          TextSpan(text: text, style: style.copyWith(fontSize: mid.toDouble()));
      painter.layout(maxWidth: size.maxWidth);
      if (painter.height <= size.maxHeight &&
          painter.minIntrinsicWidth <= size.maxWidth) {
        low = mid;
      } else {
        high = mid - 1;
      }
    }
    painter.dispose();
    return Center(
      child: SingleChildScrollView(
        child: Text(
          text,
          key: const ValueKey('glossary-show-text'),
          textScaler: TextScaler.noScaling,
          textAlign: TextAlign.center,
          style: style.copyWith(fontSize: low.toDouble()),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final en = context.language == AppLanguage.en;
    final source = _lang == GlossaryLang.pl || (en && _lang != GlossaryLang.en)
        ? GlossaryLang.en
        : GlossaryLang.pl;
    const secondary = Color(0xFFD4E5E8);
    const selected = Color(0xFF89E6D3);
    const background = Color(0xFF0D2029);
    return Scaffold(
      backgroundColor: background,
      body: SafeArea(
        child: LayoutBuilder(
            builder: (context, bounds) => Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        IconButton(
                          key: const ValueKey('glossary-show-close'),
                          tooltip: context.tr(pl: 'Zamknij', en: 'Close'),
                          icon: const Icon(Icons.close, color: Colors.white),
                          onPressed: () => Navigator.of(context).maybePop(),
                        ),
                        Expanded(
                          child: Text(
                            widget.term.text(source),
                            key: const ValueKey('glossary-show-source'),
                            maxLines: bounds.maxHeight < 360 ? 1 : 2,
                            overflow: TextOverflow.ellipsis,
                            textAlign: TextAlign.center,
                            style:
                                const TextStyle(color: secondary, fontSize: 15),
                          ),
                        ),
                        IconButton(
                          key: const ValueKey('glossary-show-rotate'),
                          tooltip:
                              context.tr(pl: 'Obróć o 180°', en: 'Rotate 180°'),
                          icon: const Icon(Icons.screen_rotation,
                              color: selected),
                          onPressed: _toggleRotation,
                        ),
                      ],
                    ),
                    Expanded(
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onDoubleTap: _toggleRotation,
                        onVerticalDragEnd: (d) {
                          if ((d.primaryVelocity ?? 0) > 600) {
                            Navigator.of(context).maybePop();
                          }
                        },
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 14, vertical: 8),
                          child: RotatedBox(
                            key: const ValueKey('glossary-show-rotation'),
                            quarterTurns: _rotated ? 2 : 0,
                            child: LayoutBuilder(builder: _translation),
                          ),
                        ),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(8, 4, 8, 8),
                      child: Center(
                        child: SingleChildScrollView(
                          scrollDirection: Axis.horizontal,
                          child: Row(children: [
                            for (final lang in GlossaryLang.values)
                              Padding(
                                padding:
                                    const EdgeInsets.symmetric(horizontal: 2),
                                child: TextButton(
                                  key: ValueKey(
                                      'glossary-show-lang-${lang.name}'),
                                  style: TextButton.styleFrom(
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 6),
                                    minimumSize: const Size(52, 48),
                                    backgroundColor: _lang == lang
                                        ? selected
                                        : const Color(0xFF243C46),
                                    foregroundColor: _lang == lang
                                        ? background
                                        : Colors.white,
                                  ),
                                  onPressed: () => setState(() => _lang = lang),
                                  child: Semantics(
                                    selected: _lang == lang,
                                    child: Text(lang.code,
                                        semanticsLabel:
                                            en ? lang.nameEn : lang.namePl,
                                        style: const TextStyle(
                                            fontWeight: FontWeight.w700)),
                                  ),
                                ),
                              ),
                          ]),
                        ),
                      ),
                    ),
                    if (bounds.maxHeight >= 430)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
                        child: Text(
                          context.tr(
                              pl: 'Dotknij napisu dwa razy, aby go obrócić. Przesuń w dół, aby zamknąć.',
                              en: 'Double-tap the text to flip it. Swipe down to close.'),
                          textAlign: TextAlign.center,
                          style:
                              const TextStyle(color: secondary, fontSize: 13),
                        ),
                      ),
                  ],
                )),
      ),
    );
  }
}
