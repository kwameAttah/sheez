#!/usr/bin/env tsx
/**
 * Pins ghanaPhonePrefixCandidates() — the expansion that lets the Customers
 * search match a phone across every stored format of the strip-only
 * `phoneNormalized` field (0…, +233…, 233…, bare national), for PARTIAL terms
 * too. Guards the real bug this fixed: a customer stored as +233553617445 was
 * invisible when searching 0553617445, yet still 409'd on create (the dup
 * check expands formats; search didn't). Pure — no Firestore / ADC needed.
 *
 *   cd server && npx tsx scripts/test-customer-phone-search.ts
 */
import { ghanaPhonePrefixCandidates } from '../src/lib/phone.js';

let failures = 0;
function includes(term: string, expected: string[], absent: string[] = []) {
  const got = ghanaPhonePrefixCandidates(term);
  for (const e of expected) {
    const ok = got.includes(e);
    if (!ok) failures++;
    console.log(`${ok ? '✓' : '✗'} "${term}" expands to include "${e}"${ok ? '' : `  (got ${JSON.stringify(got)})`}`);
  }
  for (const a of absent) {
    const ok = !got.includes(a);
    if (!ok) failures++;
    console.log(`${ok ? '✓' : '✗'} "${term}" does NOT include "${a}"`);
  }
}
function empty(term: string, label: string) {
  const got = ghanaPhonePrefixCandidates(term);
  const ok = got.length === 0;
  if (!ok) failures++;
  console.log(`${ok ? '✓' : '✗'} ${label}  →  ${JSON.stringify(got)}`);
}

// The reported bug: full local-format search must reach the E.164-stored doc.
includes('0553617445', ['0553617445', '+233553617445', '233553617445', '553617445']);
// The reverse: E.164 search must reach a locally-stored doc.
includes('+233553617445', ['+233553617445', '233553617445', '0553617445', '553617445']);
// PARTIAL local term — the case ghanaPhoneCandidates can't expand.
includes('055361', ['055361', '+23355361', '23355361', '55361']);
// Partial country-code term.
includes('23355361', ['23355361', '+23355361', '055361', '55361']);
// Bare national fragment.
includes('55361', ['55361', '055361', '+23355361', '23355361']);
// Formatting noise is stripped before expansion.
includes('055 361-7445', ['0553617445', '+233553617445']);
// Digit-less terms (name/email searches) skip the phone legs entirely.
empty('kwame', 'name term expands to []');
empty('', 'empty term expands to []');

console.log(failures === 0 ? '\nAll phone-prefix expansion checks passed.' : `\n${failures} check(s) FAILED.`);
process.exit(failures === 0 ? 0 : 1);
