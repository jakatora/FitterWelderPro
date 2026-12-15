/// Calendar date only. UTC prevents a daylight-saving transition from
/// changing the number of dates between issue and expiry.
DateTime? quoteExpiryDate(DateTime issued, int days) {
  if (days < 1 || issued.year < 1 || issued.year > 9999) return null;
  final date = DateTime.utc(issued.year, issued.month, issued.day);
  // Check before constructing a Duration. Very large pasted values can
  // otherwise wrap around and generate an apparently valid earlier date.
  if (days > DateTime.utc(9999, 12, 31).difference(date).inDays) return null;
  return date.add(Duration(days: days));
}

int? parseQuoteValidity(String raw, DateTime issued) {
  final days = int.tryParse(raw.trim(), radix: 10);
  if (days == null || quoteExpiryDate(issued, days) == null) return null;
  return days;
}

String quoteDate(DateTime d) {
  String two(int v) => v.toString().padLeft(2, '0');
  return '${d.year.toString().padLeft(4, '0')}-${two(d.month)}-${two(d.day)}';
}
