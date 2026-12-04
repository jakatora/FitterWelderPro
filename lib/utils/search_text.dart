/// Fold Polish diacritics and delimiters for local text searches.
String foldSearchText(String s) {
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
  return buf.toString().replaceAll(_searchSpaces, ' ').trim();
}

final _searchSpaces = RegExp(r'\s+');
