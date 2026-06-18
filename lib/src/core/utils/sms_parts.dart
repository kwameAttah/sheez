/// SMS Parts Calculator.
///
/// Direct Dart port of the server's `server/src/lib/sms-parts.ts`. Calculates
/// how many billable SMS segments (parts) a message splits into, based on the
/// GSM-7 vs UCS-2 encoding rules carriers use.
///
///  - GSM-7 (standard Latin): 160 chars = 1 part; multi-part = 153 chars/part.
///  - UCS-2 (Unicode/emoji):  70 chars = 1 part; multi-part = 67 chars/part.
///
/// Extended GSM-7 chars (`{ } ~ [ ] \ ^ | €`) count as 2 septets each. Any
/// character outside the GSM-7 basic + extended sets (including emoji, which are
/// surrogate pairs) forces the entire message to UCS-2.
///
/// This is used for *live composer feedback only*. The authoritative pre-send
/// figures come from the server's `cost-preview` endpoint (which also accounts
/// for the opt-out footer the backend appends).
library;

/// GSM-7 Basic Character Set (128 chars), as code points. Mirrors the TS
/// `GSM7_BASIC` set exactly.
const Set<int> _gsm7Basic = {
  // @ £ $ ¥ è é ù ì ò Ç \n Ø ø \r Å å
  0x40, 0xa3, 0x24, 0xa5, 0xe8, 0xe9, 0xf9, 0xec,
  0xf2, 0xc7, 0x0a, 0xd8, 0xf8, 0x0d, 0xc5, 0xe5,
  // Δ _ Φ Γ Λ Ω Π Ψ Σ Θ Ξ (nbsp) Æ æ ß É
  0x0394, 0x5f, 0x03a6, 0x0393, 0x039b, 0x03a9, 0x03a0, 0x03a8,
  0x03a3, 0x0398, 0x039e, 0xa0, 0xc6, 0xe6, 0xdf, 0xc9,
  // space ! " # ¤ % & ' ( ) * + , - . /
  0x20, 0x21, 0x22, 0x23, 0xa4, 0x25, 0x26, 0x27,
  0x28, 0x29, 0x2a, 0x2b, 0x2c, 0x2d, 0x2e, 0x2f,
  // 0-9
  0x30, 0x31, 0x32, 0x33, 0x34, 0x35, 0x36, 0x37, 0x38, 0x39,
  // : ; < = > ? ¡
  0x3a, 0x3b, 0x3c, 0x3d, 0x3e, 0x3f, 0xa1,
  // A-Z
  0x41, 0x42, 0x43, 0x44, 0x45, 0x46, 0x47, 0x48,
  0x49, 0x4a, 0x4b, 0x4c, 0x4d, 0x4e, 0x4f, 0x50,
  0x51, 0x52, 0x53, 0x54, 0x55, 0x56, 0x57, 0x58, 0x59, 0x5a,
  // Ä Ö Ñ Ü § ¿
  0xc4, 0xd6, 0xd1, 0xdc, 0xa7, 0xbf,
  // a-z
  0x61, 0x62, 0x63, 0x64, 0x65, 0x66, 0x67, 0x68,
  0x69, 0x6a, 0x6b, 0x6c, 0x6d, 0x6e, 0x6f, 0x70,
  0x71, 0x72, 0x73, 0x74, 0x75, 0x76, 0x77, 0x78, 0x79, 0x7a,
  // ä ö ñ ü à
  0xe4, 0xf6, 0xf1, 0xfc, 0xe0,
};

/// GSM-7 Extended Table (escape + char = 2 septets each). Mirrors the TS
/// `GSM7_EXTENDED` set.
const Set<int> _gsm7Extended = {
  0x7b, // {
  0x7d, // }
  0x7e, // ~
  0x5b, // [
  0x5d, // ]
  0x5c, // backslash
  0x5e, // ^
  0x7c, // |
  0x20ac, // €
};

/// Result of [calculateSmsParts]. Field-for-field equivalent of the TS
/// `SmsPartsResult` interface.
class SmsPartsResult {
  const SmsPartsResult({
    required this.encoding,
    required this.charCount,
    required this.parts,
    required this.charsRemaining,
    required this.maxSingle,
    required this.maxConcat,
  });

  /// `'GSM-7'` or `'UCS-2'`.
  final String encoding;

  /// Total septets (GSM-7) or code units (UCS-2).
  final int charCount;

  /// Number of billable SMS segments.
  final int parts;

  /// Chars left in the current (last) part.
  final int charsRemaining;

  /// Max chars for a single-part message.
  final int maxSingle;

  /// Max chars per part in a multi-part message.
  final int maxConcat;
}

/// Calculates SMS segmentation for [text]. Pure function — no side effects.
///
/// Edge cases mirror the TS source: an empty string yields 0 parts (GSM-7,
/// 160 remaining); any surrogate pair (emoji) forces UCS-2.
SmsPartsResult calculateSmsParts(String text) {
  if (text.isEmpty) {
    return const SmsPartsResult(
      encoding: 'GSM-7',
      charCount: 0,
      parts: 0,
      charsRemaining: 160,
      maxSingle: 160,
      maxConcat: 153,
    );
  }

  // Determine encoding by scanning code points. Dart's String.runes iterates
  // Unicode code points (combining surrogate pairs into a single rune), which
  // matches the TS use of `codePointAt`.
  var isGsm7 = true;
  var gsm7Length = 0;

  for (final code in text.runes) {
    // Surrogate-pair code points (emoji, etc.) are > 0xFFFF → not GSM-7.
    if (code > 0xffff) {
      isGsm7 = false;
      break;
    }
    if (_gsm7Basic.contains(code)) {
      gsm7Length += 1;
    } else if (_gsm7Extended.contains(code)) {
      gsm7Length += 2; // escape char + the char itself
    } else {
      isGsm7 = false;
      break;
    }
  }

  if (isGsm7) {
    const maxSingle = 160;
    const maxConcat = 153;
    final charCount = gsm7Length;

    final int parts;
    if (charCount <= maxSingle) {
      parts = charCount == 0 ? 0 : 1;
    } else {
      parts = (charCount / maxConcat).ceil();
    }

    final used =
        parts <= 1 ? charCount : (charCount % maxConcat == 0 ? maxConcat : charCount % maxConcat);
    final limit = parts <= 1 ? maxSingle : maxConcat;
    final charsRemaining = limit - used;

    return SmsPartsResult(
      encoding: 'GSM-7',
      charCount: charCount,
      parts: parts,
      charsRemaining: charsRemaining,
      maxSingle: maxSingle,
      maxConcat: maxConcat,
    );
  }

  // UCS-2 encoding. The TS source counts UTF-16 code units (JS string length),
  // where a surrogate pair = 2 code units; Dart's String.length is also the
  // UTF-16 code-unit count, so this matches exactly.
  const maxSingle = 70;
  const maxConcat = 67;
  final charCount = text.length;

  final int parts;
  if (charCount <= maxSingle) {
    parts = 1;
  } else {
    parts = (charCount / maxConcat).ceil();
  }

  final used =
      parts <= 1 ? charCount : (charCount % maxConcat == 0 ? maxConcat : charCount % maxConcat);
  final limit = parts <= 1 ? maxSingle : maxConcat;
  final charsRemaining = limit - used;

  return SmsPartsResult(
    encoding: 'UCS-2',
    charCount: charCount,
    parts: parts,
    charsRemaining: charsRemaining,
    maxSingle: maxSingle,
    maxConcat: maxConcat,
  );
}
