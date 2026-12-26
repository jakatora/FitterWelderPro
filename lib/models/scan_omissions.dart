import 'dart:convert';

/// Snapshot of *omitted* saw numbers at the time of a partial ISO import.
/// A later manual addition (even with the same number) says nothing about
/// whether the original dimension has since been verified. Store no scan,
/// external identifier, drawing title or free text in this snapshot.
class ScanOmissions {
  final int total;
  final List<int> omitted;

  const ScanOmissions._(this.total, this.omitted);

  factory ScanOmissions({required int total, required Iterable<int> omitted}) {
    final ids = omitted.toList()..sort();
    if (total < 2 ||
        total > 1000000 ||
        ids.isEmpty ||
        ids.length >= total ||
        ids.first < 1 ||
        ids.last > total ||
        ids.toSet().length != ids.length) {
      throw const FormatException('Invalid partial ISO import');
    }
    return ScanOmissions._(total, List.unmodifiable(ids));
  }

  String encode() => jsonEncode([total, ...omitted]);

  static ScanOmissions? decode(Object? raw) {
    // Older projects never recorded this. Gaps in numbering are not proof.
    if (raw == null) return null;
    if (raw is String && raw.length <= 1000000) {
      try {
        final data = jsonDecode(raw);
        if (data is List && data.length >= 2 && data.every((v) => v is int)) {
          return ScanOmissions(
              total: data.first as int, omitted: data.skip(1).cast<int>());
        }
      } on FormatException {
        // Keep a warning on damaged or unsupported backups.
      }
    }
    return const ScanOmissions._(0, []);
  }

  /// Bound the repeated PDF header, but report every skipped number in
  /// the project, CSV and text. Collapse consecutive numbers into ranges.
  String description({required bool english, bool compact = false}) {
    if (total == 0) {
      return english
          ? 'ISO import history unreadable. Check the drawing before cutting.'
          : 'Nie można odczytać historii importu ISO. Przed cięciem sprawdź rysunek.';
    }
    String tag(int id) => 'S${id.toString().padLeft(2, '0')}';
    final ranges = <String>[];
    for (var i = 0; i < omitted.length;) {
      if (compact && ranges.length == 5) {
        ranges.add('+${omitted.length - i}');
        break;
      }
      final first = omitted[i++];
      while (i < omitted.length && omitted[i] == omitted[i - 1] + 1) {
        i++;
      }
      final last = omitted[i - 1];
      ranges.add(first == last ? tag(first) : '${tag(first)}–${tag(last)}');
    }
    final saved = total - omitted.length;
    final numbers = ranges.join(', ');
    return english
        ? 'Partial ISO import · $saved of $total runs. Skipped $numbers.'
        : 'Import częściowy ISO · $saved z $total odcinków. Pominięto $numbers.';
  }
}
