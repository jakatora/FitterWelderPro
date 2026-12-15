// Słownik spawalniczy PL · EN · DE · NL · NO — model i wyszukiwarka.
//
// Dane (const) są w lib/data/welding_glossary.dart. Tu jest tylko:
//  • model terminu ([GlossaryTerm]) i kategorie,
//  • normalizacja tekstu do szukania ([normalizeGlossary]) — bez wielkości
//    liter i znaków diakrytycznych wszystkich pięciu języków,
//  • indeks zbudowany raz (leniwie) i ranking wyników ([GlossaryIndex]).
//
// Szukanie idzie po wszystkich językach naraz, po synonimach, numerach ISO
// (6520-1, 4063) i kodach (PA, VT, WPS…). Każde słowo zapytania musi wystąpić
// w terminie (jako fragment); wyżej idą trafienia dokładne i od początku.

/// Języki danych słownika (interfejs aplikacji jest tylko PL/EN).
enum GlossaryLang {
  pl('PL', 'polski', 'Polish'),
  en('EN', 'angielski', 'English'),
  de('DE', 'niemiecki', 'German'),
  nl('NL', 'niderlandzki', 'Dutch'),
  no('NO', 'norweski (bokmål)', 'Norwegian (Bokmål)');

  const GlossaryLang(this.code, this.namePl, this.nameEn);

  /// Krótki kod na przyciskach i przy tłumaczeniach.
  final String code;
  final String namePl;
  final String nameEn;

  /// Języki, które monter może wybrać jako „mój język docelowy”.
  static const List<GlossaryLang> targets = [
    GlossaryLang.de,
    GlossaryLang.nl,
    GlossaryLang.no,
    GlossaryLang.en,
    GlossaryLang.pl,
  ];

  static GlossaryLang? parse(String? raw) {
    for (final l in GlossaryLang.values) {
      if (l.name == raw) return l;
    }
    return null;
  }
}

/// Kategorie słownika w kolejności chipów na ekranie.
enum GlossaryCategory {
  process('Procesy', 'Processes'),
  imperfection('Niezgodności', 'Imperfections'),
  joint('Złącza i rowki', 'Joints and grooves'),
  position('Pozycje', 'Positions'),
  material('Materiały i spoiwa', 'Materials and consumables'),
  piping('Rury i kształtki', 'Pipes and fittings'),
  testing('Badania i dokumenty', 'Testing and documents'),
  tools('Narzędzia', 'Tools'),
  safety('BHP', 'Health and safety'),
  phrase('Zwroty na budowę', 'Site phrases');

  const GlossaryCategory(this.titlePl, this.titleEn);

  final String titlePl;
  final String titleEn;
}

/// Jeden termin (albo zwrot) w pięciu językach.
class GlossaryTerm {
  const GlossaryTerm({
    required this.id,
    required this.category,
    required this.pl,
    required this.en,
    required this.de,
    required this.nl,
    required this.no,
    this.defPl,
    this.defEn,
    this.iso6520,
    this.iso4063,
    this.code,
    this.synonyms = const {},
  });

  /// Trwały identyfikator — trafia do ulubionych w SharedPreferences.
  final String id;
  final GlossaryCategory category;

  final String pl;
  final String en;
  final String de;
  final String nl;

  /// Norweski bokmål.
  final String no;

  /// Krótka definicja (1 zdanie), opcjonalna.
  final String? defPl;
  final String? defEn;

  /// Numer referencyjny niezgodności wg ISO 6520-1 (np. '5011').
  final String? iso6520;

  /// Numer procesu wg ISO 4063 (np. '135').
  final String? iso4063;

  /// Inny kod branżowy: pozycja (PA · 1G), skrót badania (VT), WPS, 3.1…
  final String? code;

  /// Potwierdzone synonimy / określenia warsztatowe w danym języku.
  final Map<GlossaryLang, List<String>> synonyms;

  String text(GlossaryLang lang) => switch (lang) {
        GlossaryLang.pl => pl,
        GlossaryLang.en => en,
        GlossaryLang.de => de,
        GlossaryLang.nl => nl,
        GlossaryLang.no => no,
      };

  List<String> synonymsFor(GlossaryLang lang) => synonyms[lang] ?? const [];

  /// Gdy trafienie jest ukryte w innym języku lub synonimie, pokaż je
  /// od razu. Np. dla „roerledning” obok PL i DE przyda się NO Rørledning.
  String? hiddenMatch(String query, GlossaryLang source, GlossaryLang target) {
    final q = normalizeGlossary(query);
    if (q.isEmpty || !q.contains(RegExp('[a-z]'))) return null;
    final tokens = q.split(' ');
    bool matches(String raw, GlossaryLang lang) =>
        tokens.every(normalizeGlossary(raw).contains) ||
        tokens.every(normalizeGlossary(_transliterate(raw, lang)).contains);
    if (matches(text(source), source) ||
        matches(text(target), target) ||
        tokens.every(
            normalizeGlossary('${isoLabel ?? ''} ${code ?? ''}').contains)) {
      return null;
    }
    for (final lang in GlossaryLang.values) {
      if (matches(text(lang), lang)) return '${lang.code} · ${text(lang)}';
    }
    for (final lang in GlossaryLang.values) {
      for (final synonym in synonymsFor(lang)) {
        if (matches(synonym, lang)) return '${lang.code} · $synonym';
      }
    }
    return null;
  }

  /// Etykieta numeru normy do wyświetlenia, np. „ISO 6520-1: 5011”.
  String? get isoLabel {
    if (iso6520 != null) return 'ISO 6520-1: $iso6520';
    if (iso4063 != null) return 'ISO 4063: $iso4063';
    return null;
  }
}

const Map<String, String> _fold = {
  // polski
  'ą': 'a', 'ć': 'c', 'ę': 'e', 'ł': 'l', 'ń': 'n', 'ó': 'o', 'ś': 's',
  'ź': 'z', 'ż': 'z',
  // niemiecki
  'ä': 'a', 'ö': 'o', 'ü': 'u', 'ß': 'ss',
  // norweski / duński
  'ø': 'o', 'å': 'a', 'æ': 'ae',
  // niderlandzki i reszta łaciny (é w „coördinator”, ë, ï…)
  'à': 'a', 'á': 'a', 'â': 'a', 'ã': 'a',
  'ç': 'c',
  'è': 'e', 'é': 'e', 'ê': 'e', 'ë': 'e',
  'ì': 'i', 'í': 'i', 'î': 'i', 'ï': 'i',
  'ò': 'o', 'ô': 'o', 'õ': 'o',
  'ù': 'u', 'ú': 'u', 'û': 'u',
  'ý': 'y', 'ÿ': 'y',
  // indeksy dolne w CO₂ itd.
  '₂': '2', '₃': '3',
};

/// Tekst do porównywania: małe litery, bez diakrytyków (ą→a, ł→l, ä→a,
/// ö→o, ü→u, ß→ss, ø→o, å→a, æ→ae…), interpunkcja zamieniona na spacje,
/// wielokrotne spacje zwinięte. Cyfry zostają (numery ISO).
String normalizeGlossary(String input) {
  final lower = input.toLowerCase();
  final buf = StringBuffer();
  for (final rune in lower.runes) {
    // Klawiatury i wklejony tekst mogą kodować akcent osobno od litery.
    if (rune >= 0x300 && rune <= 0x36f) continue;
    final ch = String.fromCharCode(rune);
    final folded = _fold[ch];
    if (folded != null) {
      buf.write(folded);
    } else if (_isAlnum(rune)) {
      buf.write(ch);
    } else {
      buf.write(' ');
    }
  }
  return buf.toString().replaceAll(RegExp(r'\s+'), ' ').trim();
}

bool _isAlnum(int r) =>
    (r >= 0x61 && r <= 0x7a) || // a–z
    (r >= 0x30 && r <= 0x39); // 0–9

/// Warianty pisowni bez klawiatury narodowej: „ueberkopf” dla „Überkopf”,
/// „oe”/„aa” dla norweskich ø/å. Dodawane do indeksu obok formy podstawowej.
String _transliterate(String input, GlossaryLang lang) {
  final lower = input.toLowerCase();
  return switch (lang) {
    GlossaryLang.de =>
      lower.replaceAll('ä', 'ae').replaceAll('ö', 'oe').replaceAll('ü', 'ue'),
    GlossaryLang.no => lower.replaceAll('ø', 'oe').replaceAll('å', 'aa'),
    _ => lower,
  };
}

class _Entry {
  _Entry(this.term, this.order, this.forms, this.codes, this.haystack);

  final GlossaryTerm term;
  final int order;

  /// Znormalizowane formy (wszystkie języki + synonimy + warianty pisowni).
  final List<String> forms;

  /// Znormalizowane numery ISO i kody.
  final List<String> codes;

  /// Wszystko razem — do sprawdzania fragmentów.
  final String haystack;
}

/// Indeks wyszukiwania zbudowany raz dla danej listy terminów.
class GlossaryIndex {
  GlossaryIndex(List<GlossaryTerm> terms) : _entries = _build(terms);

  final List<_Entry> _entries;

  int get length => _entries.length;

  // Message text stays on this device. Unlike free text search, recognition
  // must not guess from substrings, process numbers or ambiguous abbreviations.
  late final _messageForms = _MessageForms(_entries);

  List<MessageTerm> recognize(String message) => _messageForms.match(message);

  static List<_Entry> _build(List<GlossaryTerm> terms) {
    final out = <_Entry>[];
    for (var i = 0; i < terms.length; i++) {
      final t = terms[i];
      final forms = <String>{};
      for (final lang in GlossaryLang.values) {
        final raw = [t.text(lang), ...t.synonymsFor(lang)];
        for (final r in raw) {
          final n = normalizeGlossary(r);
          if (n.isNotEmpty) forms.add(n);
          final alt = normalizeGlossary(_transliterate(r, lang));
          if (alt.isNotEmpty) forms.add(alt);
        }
      }
      final codes = <String>{
        for (final c in [t.iso6520, t.iso4063, t.code])
          if (c != null && normalizeGlossary(c).isNotEmpty)
            normalizeGlossary(c),
      };
      final haystack = [...forms, ...codes].join(' | ');
      out.add(_Entry(t, i, forms.toList(), codes.toList(), haystack));
    }
    return out;
  }

  // Prefiks z dokumentacji lub z etykiety karty. Numer normy nie jest
  // numerem procesu ani niezgodności, dlatego filtrujemy go osobno.
  static final _standard = RegExp(
    r'^(?:(?:pn |din )?en )?(?:iso *)?(4063|6520(?: 1)?)(?: |$)',
  );

  /// Wyniki dla [query] (puste zapytanie = wszystko w kolejności danych),
  /// zawężone do [category] i — jeśli podano — do identyfikatorów [onlyIds].
  List<GlossaryTerm> search(
    String query, {
    GlossaryCategory? category,
    Set<String>? onlyIds,
  }) {
    final normalized = normalizeGlossary(query);
    if (normalized.isEmpty && query.trim().isNotEmpty) return [];
    final standard = _standard.firstMatch(normalized);
    final family = standard?.group(1);
    final q = normalized.substring(standard?.end ?? 0);
    final tokens =
        q.isEmpty ? const <String>[] : q.split(' ').toList(growable: false);
    final scored = <({_Entry e, int score})>[];
    for (final e in _entries) {
      if (category != null && e.term.category != category) continue;
      if (onlyIds != null && !onlyIds.contains(e.term.id)) continue;
      if (family != null) {
        final code = family == '4063' ? e.term.iso4063 : e.term.iso6520;
        if (code == null) continue;
        if (tokens.isNotEmpty &&
            int.tryParse(tokens.first) != null &&
            !code.startsWith(tokens.first)) {
          continue;
        }
      }
      if (tokens.isEmpty) {
        scored.add((e: e, score: 0));
        continue;
      }
      if (!tokens.every(e.haystack.contains)) continue;
      scored.add((e: e, score: _score(e, q)));
    }
    scored.sort((a, b) {
      final s = b.score.compareTo(a.score);
      return s != 0 ? s : a.e.order.compareTo(b.e.order);
    });
    return [for (final s in scored) s.e.term];
  }

  static int _score(_Entry e, String q) {
    var best = 10;
    for (final c in e.codes) {
      if (c == q) return 120;
      if (c.split(' ').any((part) => part == q)) best = 110;
      if (c.startsWith(q) && best < 90) best = 90;
    }
    for (final f in e.forms) {
      if (f == q) return 100;
      if (f.startsWith(q)) {
        if (best < 80) best = 80;
      } else if (best < 60 && f.split(' ').any((w) => w.startsWith(q))) {
        best = 60;
      } else if (best < 40 && f.contains(q)) {
        best = 40;
      }
    }
    return best;
  }
}

/// A literal excerpt with its original spelling and a dictionary entry.
typedef MessageTerm = ({String source, GlossaryTerm term});

class _MessageForms {
  final _terms = <String, GlossaryTerm?>{};
  final _maxWords = <String, int>{};
  static final _token = RegExp(r'[\p{L}\p{M}\p{N}]+', unicode: true);
  static final _private =
      RegExp(r'\S+@\S+|(?:https?://|www\.)\S+', caseSensitive: false);
  static final _dn = RegExp(r'^DN(?=\d+$)', caseSensitive: false);
  static final _separator = RegExp(r'^[\p{Zs}\t&/\-‐‑–]+$', unicode: true);
  static final _start = RegExp(r'(?:^|[.!?;\n\r])[ \t]*$');
  static final _end = RegExp(r'^[ \t]*(?:$|[.!?;\n\r])');
  static final _brackets = RegExp(r'\s+\([a-zA-Z&]{2,6}\)$');

  static final _phraseSeparator = RegExp(r"^[\p{Zs}\t,.!?'’]+$", unicode: true);
  static String _punctuation(String input) => input
      .replaceFirst(RegExp(r'[.!?]+$'), '')
      .replaceAll(RegExp(r"[^,.!?'’]"), '')
      .replaceAll('’', "'");

  _MessageForms(List<_Entry> entries) {
    for (final entry in entries) {
      final term = entry.term;
      final code = term.code?.split(' · ').first;
      final names = {
        ...entry.forms,
        if (code != null && !RegExp(r'^\d').hasMatch(code))
          normalizeGlossary(code),
        for (final lang in GlossaryLang.values)
          normalizeGlossary(term.text(lang).replaceFirst(_brackets, '')),
        if (term.isoLabel != null) normalizeGlossary(term.isoLabel!),
      };
      for (final name in names) {
        if (name.length < 2 || !RegExp('[a-z]').hasMatch(name)) continue;
        final parts = name.split(' ');
        if ((_maxWords[parts.first] ?? 0) < parts.length) {
          _maxWords[parts.first] = parts.length;
        }
        if (_terms.containsKey(name) && _terms[name] != term) {
          _terms[name] = null;
        } else {
          _terms[name] = term;
        }
      }
    }
  }

  List<MessageTerm> match(String message) {
    // Replace URLs and email addresses without moving the offsets.
    final clean =
        message.replaceAllMapped(_private, (m) => ' ' * (m.end - m.start));
    final words = _token.allMatches(clean).toList();
    final folded = words.map((m) {
      final value = m.group(0)!;
      return _dn.hasMatch(value) ? 'dn' : normalizeGlossary(value);
    }).toList();
    final matches = <MessageTerm>[];
    final seen = <String>{};
    for (var i = 0; i < words.length; i++) {
      final max = _maxWords[folded[i]] ?? 0;
      final start = words[i].start;
      var last = i - 1;
      GlossaryTerm? best;
      var name = '';
      var phraseOnly = false;
      for (var j = i; j < words.length && j < i + max; j++) {
        final end = words[j].end;
        if (j > i) {
          final gap = message.substring(words[j - 1].end, words[j].start);
          if (!_separator.hasMatch(gap) &&
              !(name.startsWith('iso ') && gap.trim() == ':')) {
            if (!_phraseSeparator.hasMatch(gap)) break;
            phraseOnly = true;
          }
        }
        name = j == i ? folded[j] : '$name ${folded[j]}';
        final candidate = _terms[name];
        if (candidate == null) continue;
        final phrase = candidate.category == GlossaryCategory.phrase;
        if (phraseOnly && !phrase) continue;
        final raw = message.substring(start, end);
        if (name.length == 2 && name != 'dn' && raw != raw.toUpperCase()) {
          continue;
        }
        if (name == 'p id' && !raw.contains('&')) continue;
        // Never translate part of a longer sentence as a complete request.
        if (phrase) {
          final left = message.substring(0, start);
          final right = message.substring(end);
          if (!_start.hasMatch(left) || !_end.hasMatch(right)) continue;
          final question = right.trimLeft().startsWith('?');
          final punctuation = _punctuation(raw);
          if (!GlossaryLang.values.any((lang) {
            final original = candidate.text(lang);
            return normalizeGlossary(original) == name &&
                _punctuation(original) == punctuation &&
                (!question || original.endsWith('?'));
          })) {
            continue;
          }
        }
        best = candidate;
        last = j;
      }
      if (best != null) {
        if (seen.add(best.id)) {
          final end =
              folded[i] == 'dn' && i == last ? start + 2 : words[last].end;
          matches.add((source: message.substring(start, end), term: best));
        }
        i = last;
      }
    }
    return matches;
  }
}
