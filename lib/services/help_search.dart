import '../data/help_entries.dart';
import '../i18n/app_language.dart';

// Lightweight search for the help knowledge base.
// Strategy: normalize query → split into terms → score each entry by which
// fields contain which term. Tags + question carry the highest weight; answer
// text is consulted last (lots of false-positive risk).
//
// We deliberately avoid Levenshtein / fuzzy distance libraries — they add bulk
// and rarely beat a well-curated tags list for short technical queries.

class HelpSearchResult {
  /// Owning category (used to render filter chips and group results).
  final HelpCategory category;
  final HelpEntry entry;

  /// Higher is better. 0 means no match.
  final int score;

  /// Tokens that actually matched, lower-cased — used by the UI to highlight
  /// the relevant words in question / answer text.
  final List<String> matchedTerms;

  const HelpSearchResult({
    required this.category,
    required this.entry,
    required this.score,
    required this.matchedTerms,
  });
}

/// Strip common Polish (and English plural) inflection suffixes so "kolano",
/// "kolana", "kolanka", "kolanami" all collapse to the same stem. Crude —
/// no real morphology — but cheap and catches the most common false-negatives
/// in routine fitter queries. We never strip below 4 chars (else "rura" →
/// "" garbage).
String _stem(String word) {
  if (word.length <= 4) return word;
  // Order matters — longest suffix first.
  const suffixes = <String>[
    'owanie', 'iastego', 'iastej', 'owego', 'owej', 'iach',
    'ami', 'iem', 'ach', 'owi', 'ego', 'emu', 'imi', 'ymi', 'owy',
    'owa', 'owe', 'iej', 'iom', 'ich', 'ych',
    'ami', 'om', 'ów', 'ie', 'ia', 'ii', 'em',
    'es', 'er', // english plurals / -er
    'y', 'i', 'u', 'a', 'e', 'o',
  ];
  for (final suf in suffixes) {
    if (word.length > suf.length + 3 && word.endsWith(suf)) {
      return word.substring(0, word.length - suf.length);
    }
  }
  return word;
}

final RegExp _spaces = RegExp(r'\s+');

/// Results of [normalizeForSearch] for long, constant texts (help answers,
/// tool titles and keywords are normalised on every search — the assistant
/// searches on every unrecognised utterance). Bounded; cleared when full.
final Map<String, String> _normalized = {};
const int _normalizedLimit = 4096;

/// Normalises a string for matching: lowercased, accents folded, punctuation
/// reduced to spaces. Polish-aware: ą→a, ż→z, etc.
String normalizeForSearch(String s) {
  final cached = _normalized[s];
  if (cached != null) return cached;
  final lower = s.toLowerCase();
  final buf = StringBuffer();
  for (final ch in lower.runes) {
    switch (ch) {
      case 0x105: buf.write('a'); // ą
      case 0x107: buf.write('c'); // ć
      case 0x119: buf.write('e'); // ę
      case 0x142: buf.write('l'); // ł
      case 0x144: buf.write('n'); // ń
      case 0xF3: buf.write('o'); // ó
      case 0x15B: buf.write('s'); // ś
      case 0x17A: buf.write('z'); // ź
      case 0x17C: buf.write('z'); // ż
      default:
        // collapse anything non-alphanumeric to a single space so terms split
        if ((ch >= 0x61 && ch <= 0x7A) || (ch >= 0x30 && ch <= 0x39)) {
          buf.writeCharCode(ch);
        } else {
          buf.write(' ');
        }
    }
  }
  // Squash multiple spaces.
  final out = buf.toString().replaceAll(_spaces, ' ').trim();
  if (_normalized.length >= _normalizedLimit) _normalized.clear();
  _normalized[s] = out;
  return out;
}

/// Source offsets for emphasis in the displayed question or answer. Searching
/// folds accents and collapses punctuation; indexing the original with those
/// offsets would highlight the wrong letters after a dash, emoji or extra space.
Iterable<({int start, int end})> helpHighlights(
    String source, List<String> terms) sync* {
  for (final word in _sourceWords.allMatches(source)) {
    final folded = normalizeForSearch(word[0]!);
    var cursor = 0;
    while (cursor < folded.length) {
      var start = folded.length;
      var length = 0;
      for (final term in terms) {
        if (term.isEmpty) continue;
        final index = folded.indexOf(term, cursor);
        if (index >= 0 && (index < start || (index == start && term.length > length))) {
          start = index;
          length = term.length;
        }
      }
      if (length == 0) break;
      yield (start: word.start + start, end: word.start + start + length);
      cursor = start + length;
    }
  }
}

final _sourceWords = RegExp(r'[a-zA-Z0-9ąćęłńóśźżĄĆĘŁŃÓŚŹŻ]+');

/// Search the entire knowledge base. Returns results sorted by score, then
/// alphabetically by question text. An empty query returns nothing — the UI
/// shows the category tree in that case.
List<HelpSearchResult> searchHelp(
  String rawQuery,
  AppLanguage lang, {
  String? categoryFilter,
  int limit = 80,
}) {
  final query = normalizeForSearch(rawQuery).replaceAllMapped(
      RegExp(r'\b(dn|nps)(\d+)\b'), (m) => '${m[1]} ${m[2]}');
  if (query.isEmpty) return const [];

  final terms = query.split(' ').where((t) => t.length >= 2).toSet();
  if (terms.isEmpty || limit <= 0) return const [];
  final termStems = terms.map((t) => (term: t, stem: _stem(t))).toList(growable: false);

  final results = <HelpSearchResult>[];

  for (final cat in kHelpCategories) {
    if (categoryFilter != null && cat.id != categoryFilter) continue;

    final catTitleN = normalizeForSearch(cat.title(lang));

    for (final entry in cat.entries) {
      final qN = normalizeForSearch(entry.question(lang));
      final aN = normalizeForSearch(entry.answer(lang));
      final tagsN = entry.tags.map((t) => normalizeForSearch(t)).toList();

      var score = 0;
      final matched = <String>{};

      for (final ts in termStems) {
        final term = ts.term;
        final stem = ts.stem;
        final wholeTerm = const {'dn', 'nps', 'od', 'id', 'ce'}.contains(term) ||
            RegExp(r'^\d+$').hasMatch(term);
        bool containsTerm(String text) => wholeTerm
            ? ' $text '.contains(' $term ')
            : text.contains(term);

        // Tag matches — strongest signal. Exact > prefix > contains > stem.
        var tagHit = false;
        for (final tag in tagsN) {
          if (tag == term) {
            score += 12;
            tagHit = true;
            break;
          }
          if (!wholeTerm && tag.startsWith(term)) {
            score += 8;
            tagHit = true;
            break;
          }
          if (!wholeTerm && tag.contains(term)) {
            score += 5;
            tagHit = true;
            break;
          }
          // Stem fallback only if the term is long enough to matter and the
          // stem differs from the term itself.
          if (stem.length >= 4 && stem != term && tag.contains(stem)) {
            score += 4;
            tagHit = true;
            break;
          }
        }
        if (tagHit) matched.add(term);

        // Question — strong signal as it's what the user is "asking".
        if (containsTerm(qN)) {
          score += 10;
          matched.add(term);
        } else if (stem.length >= 4 && stem != term && qN.contains(stem)) {
          // Stemmed question hit — half-weight of literal.
          score += 6;
          matched.add(term);
        }

        // Category title — context boost.
        if (containsTerm(catTitleN)) score += 2;

        // Answer — weakest, but useful for buried technical terms.
        if (containsTerm(aN)) {
          score += 3;
          matched.add(term);
        } else if (stem.length >= 4 && stem != term && aN.contains(stem)) {
          score += 2;
          matched.add(term);
        }
      }

      // Multi-term AND bonus — results that hit every term in the query
      // beat scatter-hit results with the same per-term score.
      if (matched.length == terms.length && terms.length > 1) {
        score += 6 * terms.length;
      }

      // Require at least one of the query terms to actually match something.
      if (score > 0 && matched.isNotEmpty) {
        // Bonus: phrase match (the full query appears as a substring of question)
        // beats scattered word matches.
        if (qN.contains(query)) score += 15;

        results.add(HelpSearchResult(
          category: cat,
          entry: entry,
          score: score,
          matchedTerms: matched.toList(),
        ));
      }
    }
  }

  results.sort((a, b) {
    final byScore = b.score.compareTo(a.score);
    if (byScore != 0) return byScore;
    return a.entry.question(lang).compareTo(b.entry.question(lang));
  });

  if (results.length > limit) return results.sublist(0, limit);
  return results;
}
