/// Printed identity saved with a quote source, independent of the editable
/// quote label, row order and local database ids. Equal numbers are only
/// a reason to compare scopes, never evidence that two welds are identical.
class IsoIssue {
  const IsoIssue._(this.number, this.revision);
  final String number;
  final String revision;

  String get key => number.toUpperCase().replaceAll(RegExp(r'\s+'), '');

  static IsoIssue? from(String? number, String? revision) {
    final text = number?.trim() ?? '';
    if (text.isEmpty ||
        !RegExp(r'[\p{L}\p{N}]', unicode: true).hasMatch(text)) {
      return null;
    }
    return IsoIssue._(text, revision?.trim() ?? '');
  }

  Map<String, String> toJson() => {'number': number, 'rev': revision};

  static IsoIssue? read(Object? raw) => switch (raw) {
        {'number': String value, 'rev': String revision} =>
          from(value, revision),
        _ => null,
      };
}
