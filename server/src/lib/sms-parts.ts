/**
 * SMS Parts Calculator
 *
 * Calculates the number of SMS segments (parts) a message will be split into,
 * based on GSM-7 vs UCS-2 encoding rules.
 *
 * GSM-7 (standard Latin): 160 chars = 1 part; multi-part = 153 chars/part
 * UCS-2 (Unicode/emoji):  70 chars = 1 part; multi-part = 67 chars/part
 *
 * Extended GSM-7 chars ({ } ~ [ ] \ ^ | €) count as 2 septets each.
 * Any character outside GSM-7 basic + extended forces entire message to UCS-2.
 */

// GSM-7 Basic Character Set (128 chars)
const GSM7_BASIC = new Set([
  // @ £ $ ¥ è é ù ì ò Ç \n Ø ø \r Å å
  0x40, 0xa3, 0x24, 0xa5, 0xe8, 0xe9, 0xf9, 0xec,
  0xf2, 0xc7, 0x0a, 0xd8, 0xf8, 0x0d, 0xc5, 0xe5,
  // Δ _ Φ Γ Λ Ω Π Ψ Σ Θ Ξ   Æ æ ß É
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
]);

// GSM-7 Extended Table (escape + char = 2 septets each)
const GSM7_EXTENDED = new Set([
  0x7b,   // {
  0x7d,   // }
  0x7e,   // ~
  0x5b,   // [
  0x5d,   // ]
  0x5c,   // backslash
  0x5e,   // ^
  0x7c,   // |
  0x20ac, // €
]);

export interface SmsPartsResult {
  encoding: 'GSM-7' | 'UCS-2';
  charCount: number;       // Total septets (GSM-7) or code units (UCS-2)
  parts: number;           // Number of billable SMS segments
  charsRemaining: number;  // Chars left in the current (last) part
  maxSingle: number;       // Max chars for a single-part message
  maxConcat: number;       // Max chars per part in multi-part messages
}

export function calculateSmsParts(text: string): SmsPartsResult {
  if (!text || text.length === 0) {
    return {
      encoding: 'GSM-7',
      charCount: 0,
      parts: 0,
      charsRemaining: 160,
      maxSingle: 160,
      maxConcat: 153,
    };
  }

  // Determine encoding: scan every character
  let isGsm7 = true;
  let gsm7Length = 0;

  for (let i = 0; i < text.length; i++) {
    const code = text.codePointAt(i)!;

    // Handle surrogate pairs (emoji, etc.)
    if (code > 0xffff) {
      isGsm7 = false;
      break;
    }

    if (GSM7_BASIC.has(code)) {
      gsm7Length += 1;
    } else if (GSM7_EXTENDED.has(code)) {
      gsm7Length += 2; // escape char + the char itself
    } else {
      isGsm7 = false;
      break;
    }
  }

  if (isGsm7) {
    const maxSingle = 160;
    const maxConcat = 153;
    const charCount = gsm7Length;

    let parts: number;
    if (charCount <= maxSingle) {
      parts = charCount === 0 ? 0 : 1;
    } else {
      parts = Math.ceil(charCount / maxConcat);
    }

    const used = parts <= 1 ? charCount : charCount % maxConcat || maxConcat;
    const limit = parts <= 1 ? maxSingle : maxConcat;
    const charsRemaining = limit - used;

    return { encoding: 'GSM-7', charCount, parts, charsRemaining, maxSingle, maxConcat };
  }

  // UCS-2 encoding
  // Count UTF-16 code units (surrogate pairs = 2 code units)
  const maxSingle = 70;
  const maxConcat = 67;
  const charCount = text.length; // JS string length = UTF-16 code units

  let parts: number;
  if (charCount <= maxSingle) {
    parts = 1;
  } else {
    parts = Math.ceil(charCount / maxConcat);
  }

  const used = parts <= 1 ? charCount : charCount % maxConcat || maxConcat;
  const limit = parts <= 1 ? maxSingle : maxConcat;
  const charsRemaining = limit - used;

  return { encoding: 'UCS-2', charCount, parts, charsRemaining, maxSingle, maxConcat };
}
