import 'dart:convert';

bool Function(String) privateByteMatcher(Iterable<List<int>> sequences) {
  final alternatives = sequences
      .map((bytes) => bytes.join(r'\s*,\s*'))
      .join('|');
  final decimal =
      r'(?:\[|,)\s*(?:' + alternatives + r')(?=\s*(?:,|\]|\.{3}|…|[\r\n]|$))';
  // Match padded and unpadded forms without folding Base64 letter case.
  final encoded = {
    for (final bytes in sequences) ...[
      base64Encode(bytes).replaceAll('=', ''),
      base64UrlEncode(bytes).replaceAll('=', ''),
    ],
  };
  final literal = RegExp([decimal, ...encoded.map(RegExp.escape)].join('|'));
  final tokens = RegExp(r'[A-Za-z0-9+/_-]{6,}');
  // Latin-1 maps each byte to one code unit, preserving frame boundaries.
  final markers = sequences.map((bytes) => latin1.decode(bytes)).toList();
  return (text) {
    if (literal.hasMatch(text)) return true;
    for (final match in tokens.allMatches(text)) {
      final token = match[0]!;
      if (token.length % 4 == 1) continue;
      try {
        final frame = latin1.decode(base64.decode(base64.normalize(token)));
        if (markers.any(frame.contains)) return true;
      } on FormatException {
        // Ordinary words can also match the Base64 alphabet.
        continue;
      }
    }
    return false;
  };
}
