/// Use the same width, dash and case normalization for literal offsets
/// and named identifiers. Callers that need source offsets must not trim.
int foldSearchCodePoint(int c) => switch (c) {
  0x00a0 || 0x2007 || 0x202f || 0x3000 => 0x20,
  0x2010 || 0x2011 => 0x2d,
  >= 0xff01 && <= 0xff5e => c - 0xfee0,
  _ => c,
};

String foldSearchText(String text) =>
    String.fromCharCodes(text.runes.map(foldSearchCodePoint)).toLowerCase();
