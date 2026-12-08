#!/usr/bin/env tsx
/**
 * Pins the pure host-handling of the custom-domain feature: normalizeHost() (the
 * one canonicalizer used on attach, lookup and link building) and isValidHost()
 * (the pre-attach FQDN gate). No Firestore / ADC needed — these are pure.
 *
 *   cd server && npx tsx scripts/test-custom-domain.ts
 */
import { normalizeHost, isValidHost } from '../src/services/domain.service.js';

let failures = 0;
function eq(actual: unknown, expected: unknown, label: string) {
  const ok = actual === expected;
  if (!ok) failures++;
  console.log(`${ok ? '✓' : '✗'} ${label}  →  ${JSON.stringify(actual)}${ok ? '' : ` (expected ${JSON.stringify(expected)})`}`);
}

// normalizeHost: lowercase, strip scheme / path / query / port / trailing dot.
eq(normalizeHost('  App.Acme.COM  '), 'app.acme.com', 'trims + lowercases');
eq(normalizeHost('https://app.acme.com/order/x'), 'app.acme.com', 'strips scheme + path');
eq(normalizeHost('app.acme.com:8443'), 'app.acme.com', 'strips port');
eq(normalizeHost('app.acme.com.'), 'app.acme.com', 'strips trailing dot');
eq(normalizeHost('http://app.acme.com?x=1'), 'app.acme.com', 'strips scheme + query');

// isValidHost: dotted FQDN only; www kept as-is (distinct identity).
eq(isValidHost('app.acme.com'), true, 'accepts subdomain FQDN');
eq(isValidHost('acme.com'), true, 'accepts apex FQDN');
eq(isValidHost('www.acme.com'), true, 'accepts www host');
eq(isValidHost('localhost'), false, 'rejects single label');
eq(isValidHost('-bad.acme.com'), false, 'rejects leading-hyphen label');
eq(isValidHost('app.acme.com/order'), false, 'rejects a non-normalized value with a path');
eq(isValidHost(''), false, 'rejects empty');

console.log(failures === 0 ? '\nAll custom-domain host checks passed.' : `\n${failures} check(s) FAILED.`);
process.exit(failures === 0 ? 0 : 1);
