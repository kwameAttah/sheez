/**
 * DISH TAGS — the field that makes Asetena's search work.
 *
 * A customer types "banku". Asetena matches that word against generic dish tags
 * on menu items, not against item names, because no shop calls the thing
 * "banku": it is "Banku with Grilled Tilapia", "Auntie's Special Waakye",
 * "Party Jollof (Large)". An item with no tag is unreachable — it can never
 * appear in a dish search no matter how close the shop is.
 *
 * Our products carry no `dishTags` field, and asking six live stores to
 * retro-tag several hundred items is not a shipping plan. So tags are DERIVED,
 * here, from the item's own name and its category — the two strings a shop
 * already filled in. This file is the only seam: extending `DISH_LEXICON`
 * makes every existing item on every store searchable by the new dish on the
 * next call, with no migration and nothing for a shop to do.
 *
 * Two rules from the vendor guide shape the output:
 *   - tags are lowercase, hyphenated and GENERIC ("jollof", never
 *     "party-jollof-large");
 *   - unknown tags are ignored today and become searchable as Asetena's dish
 *     set grows, so sending a plausible extra tag costs nothing while sending
 *     none costs the item its entire visibility.
 *
 * That second rule is why an item matching nothing in the lexicon still gets a
 * conservative fallback tag built from its own significant words ("shawarma",
 * "pizza"): those are words a Ghanaian customer really does type, and the
 * alternative is an item that cannot be found at all.
 */

/** Canonical tag → the words a menu actually uses for it. */
const DISH_LEXICON: ReadonlyArray<readonly [string, readonly string[]]> = [
  // The six Asetena knows today.
  ['banku', ['banku', 'akple']],
  ['waakye', ['waakye', 'waache', 'wakye']],
  ['jollof', ['jollof', 'jolof', 'djollof']],
  ['fufu', ['fufu', 'foufou', 'fufuo', 'akufu']],
  ['kelewele', ['kelewele', 'kele wele']],
  ['red-red', ['red red', 'red-red', 'redred']],
  // Sent anyway — ignored until Asetena learns them, then live everywhere at once.
  ['kenkey', ['kenkey', 'komi', 'dokono', 'kormi']],
  ['tuo-zaafi', ['tuo zaafi', 'tuo-zaafi', 'tz', 'tuozaafi']],
  ['omo-tuo', ['omo tuo', 'omotuo', 'rice ball', 'rice balls']],
  ['ampesi', ['ampesi', 'ampesie']],
  ['yam', ['yam', 'yams', 'puna']],
  ['plantain', ['plantain', 'plantains', 'kaakro', 'tatale']],
  ['rice', ['rice', 'boiled rice', 'plain rice']],
  ['fried-rice', ['fried rice']],
  ['waakye-stew', ['waakye stew', 'shito stew']],
  ['shito', ['shito']],
  ['gari', ['gari', 'garri', 'gari foto', 'eba']],
  ['kokonte', ['kokonte', 'konkonte', 'face the wall']],
  ['light-soup', ['light soup', 'nkrakra']],
  ['groundnut-soup', ['groundnut soup', 'peanut soup', 'nkatie', 'nkatenkwan']],
  ['palm-nut-soup', ['palm nut soup', 'palmnut', 'abenkwan']],
  ['okro-soup', ['okro', 'okra', 'okro soup', 'okra soup']],
  ['kontomire', ['kontomire', 'palava sauce', 'palaver sauce', 'nkontomire']],
  ['tilapia', ['tilapia']],
  ['fish', ['fish', 'salmon', 'tuna', 'keta school boys', 'momoni']],
  ['chicken', ['chicken', 'wings', 'drumstick', 'gizzard']],
  ['goat', ['goat', 'mutton']],
  ['beef', ['beef', 'steak', 'wele', 'cow skin']],
  ['pork', ['pork', 'bacon', 'ham']],
  ['khebab', ['khebab', 'kebab', 'chichinga', 'suya']],
  ['salad', ['salad', 'coleslaw']],
  ['soup', ['soup']],
  ['stew', ['stew', 'sauce']],
  ['pizza', ['pizza']],
  ['burger', ['burger', 'cheeseburger', 'hamburger']],
  ['shawarma', ['shawarma', 'shawama', 'schwarma']],
  ['spring-rolls', ['spring roll', 'spring rolls']],
  ['noodles', ['noodles', 'indomie', 'spaghetti', 'pasta', 'macaroni']],
  ['sandwich', ['sandwich', 'toastie']],
  ['pie', ['meat pie', 'pie']],
  ['bread', ['bread', 'sugar bread', 'tea bread', 'bofrot', 'bofloat', 'puff puff']],
  ['porridge', ['porridge', 'koko', 'hausa koko', 'oats', 'tom brown']],
  ['smoothie', ['smoothie', 'milkshake', 'shake']],
  ['juice', ['juice', 'sobolo', 'bissap', 'asaana', 'lamugin']],
  ['drink', ['drink', 'soda', 'malt', 'water', 'coke', 'fanta', 'sprite']],
  ['coffee', ['coffee', 'espresso', 'latte', 'cappuccino']],
  ['tea', ['tea', 'lipton']],
  ['ice-cream', ['ice cream', 'sundae', 'gelato']],
  ['cake', ['cake', 'cupcake', 'brownie', 'donut', 'doughnut']],
  ['breakfast', ['breakfast', 'omelette', 'omelet', 'scrambled egg', 'egg sandwich']],
  ['egg', ['egg', 'eggs', 'boiled egg']],
];

/** Words that carry no dish meaning — never a fallback tag on their own. */
const STOPWORDS = new Set([
  'and', 'with', 'the', 'a', 'an', 'of', 'in', 'on', 'for', 'or', 'plus',
  'special', 'large', 'medium', 'small', 'regular', 'extra', 'combo', 'meal',
  'plate', 'pack', 'size', 'full', 'half', 'single', 'double', 'set', 'mix',
  'mixed', 'hot', 'cold', 'fresh', 'new', 'our', 'best', 'super', 'deluxe',
  'party', 'classic', 'original', 'signature', 'house', 'daily', 'today',
  'served', 'includes', 'assorted', 'auntie', 'aunties', 'mama', 'papa',
  'grilled', 'fried', 'boiled', 'roasted', 'baked', 'spicy', 'sweet',
]);

/** Lowercase, strip punctuation, collapse whitespace. */
function normalize(input: string): string {
  return input
    .toLowerCase()
    .replace(/[^a-z0-9\s-]/g, ' ')
    .replace(/[-_]/g, ' ')
    .replace(/\s+/g, ' ')
    .trim();
}

/** True when `phrase` appears in `haystack` on whole-word boundaries. */
function containsPhrase(haystack: string, phrase: string): boolean {
  const padded = ` ${haystack} `;
  return padded.includes(` ${phrase} `) || padded.includes(` ${phrase}s `);
}

/** Tags for one menu item, most specific first. Capped — 6 is plenty. */
export function dishTagsFor(
  name: string,
  categoryName?: string | null,
  description?: string | null,
): string[] {
  // Name and category are authoritative. Description is searched too but is
  // noisier, so it only ever ADDS a lexicon hit — never a fallback word.
  const strong = normalize([name, categoryName ?? ''].join(' '));
  const all = normalize([name, categoryName ?? '', description ?? ''].join(' '));
  const tags: string[] = [];

  for (const [tag, aliases] of DISH_LEXICON) {
    if (aliases.some((alias) => containsPhrase(all, alias))) tags.push(tag);
  }

  if (!tags.length) {
    // Nothing known matched. Rather than ship an unreachable item, fall back to
    // its own significant words — the words a customer would actually type.
    const words = strong
      .split(' ')
      .filter((w) => w.length >= 3 && !STOPWORDS.has(w) && !/^\d+$/.test(w));
    for (const w of words.slice(0, 3)) tags.push(w);
  }

  return Array.from(new Set(tags)).slice(0, 6);
}

/**
 * Does an item match what the customer said? Compares the customer's own words
 * ("banku", "jollof rice") against the item's tags AND its name, so a search
 * still works for a dish the lexicon has never heard of.
 */
export function matchesDishQuery(query: string, name: string, tags: string[]): boolean {
  const q = normalize(query);
  if (!q) return false;
  const haystack = normalize(name);
  const queryTags = dishTagsFor(query);

  // Whole query as a phrase — "jollof rice" against "Party Jollof Rice".
  if (containsPhrase(haystack, q)) return true;
  // Any tag the query itself resolves to — "wakye" and "waakye" are one dish.
  if (queryTags.some((t) => tags.includes(t))) return true;
  // Finally each significant word of the query, against tags or the item name.
  const words = q.split(' ').filter((w) => w.length >= 3 && !STOPWORDS.has(w));
  return words.some((w) => tags.includes(w) || containsPhrase(haystack, w));
}

/** Exported for the pin test — the vocabulary itself, free of any I/O. */
export const KNOWN_DISH_TAGS = DISH_LEXICON.map(([tag]) => tag);
