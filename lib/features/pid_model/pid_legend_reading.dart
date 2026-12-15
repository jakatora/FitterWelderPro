import 'pid_info.dart';

/// For reviewed rows each label is a separate printed phrase. For any other
/// image the readers propose alternatives for the SAME phrase. Never merge
/// alternatives or discard an unknown one when choosing a valve type.
class LegendReading {
  LegendReading(List<String> captions, {this.reviewed = false})
      : words = captions
            .map((s) => s.trim().replaceAll(RegExp(r'\s+'), ' '))
            .where((s) => s.isNotEmpty)
            .toSet()
            .toList(growable: false);
  final List<String> words;
  final bool reviewed;
  String get original => words.join(reviewed ? ' ' : ' / ');

  static List<List<String>> _exact(String word) {
    final names = pidLabelNames(word);
    if (names.isNotEmpty) return [names];
    // OCR often reads both lines of the cap-valve caption as one string.
    // Require the pattern and the spindle option independently and in full.
    final part = RegExp(
            r'^Kappenventil,?\s+(Eck|Durchgang)\s+(mit|ohne)\s+Spindelverlängerung$',
            caseSensitive: false)
        .firstMatch(word);
    if (part == null) return [];
    return [
      pidLabelNames('Kappenventil, ${part[1]}'),
      pidLabelNames('${part[2]} Spindelverlängerung')
    ];
  }

  late final alternatives = words.map(_exact).toList(growable: false);
  late final bool exact = alternatives.isNotEmpty &&
      alternatives.every((parts) =>
          parts.isNotEmpty && parts.every((names) => names.length >= 2));
  late final bool conflicting = !reviewed &&
      words.length > 1 &&
      (!exact ||
          alternatives
                  .map((parts) => parts.map((n) => n[1]).join(' · '))
                  .toSet()
                  .length !=
              1);

  String title(bool pl) {
    if (conflicting) return '';
    if (reviewed) return words.map((w) => translatePid(w, pl) ?? w).join(' · ');
    if (!exact) return '';
    return alternatives.first.map((names) => names[pl ? 0 : 1]).join(' · ');
  }

  Iterable<String> get searchTerms sync* {
    yield* words;
    for (final parts in alternatives) {
      for (final names in parts) {
        yield* names;
      }
    }
  }

  ValveType? get valve {
    if (!exact || conflicting) return null;
    return switch (alternatives.first.first[1]) {
      'Ball valve' => ValveType.ball,
      'Check valve' => ValveType.check,
      'Threaded-flange butterfly valve' => ValveType.butterfly,
      'Angle-pattern cap valve' => ValveType.angle,
      'Safety relief valve' => ValveType.safety,
      'Diaphragm valve' => ValveType.diaphragm,
      _ => null,
    };
  }
}
