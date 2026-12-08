#!/usr/bin/env tsx
/**
 * Seed the Smoovie menu (tenant slug: smoovie) into Firestore.
 * Menu source: "FINAL SMOOVIE MENU for ordering platform.docx" (July 2026),
 * normalized:
 *   - multi-price lines become separate size-suffixed products (platform
 *     precedent: shawarma-joint "Chicken Shawarma (Large)") — mains 60/80/100 →
 *     (Small)/(Medium)/(Large); pizzas (Medium)/(Large); buckets (3L)/(5L);
 *     Loaded Fries (Regular)/(Large). NO modifier groups.
 *   - Twi/local item names kept verbatim.
 *   - "Soups & Stew Buckets" category is flagged `isBuckets: true` and the
 *     `publicShowBuckets` storefront toggle is enabled.
 *   - a private-only "Daily Menu" category: 35 dishes (7 days x 5), each a
 *     product with `privateOnly: true` + price 0, ordered only through a
 *     "Smoovie Daily Menu" private link whose per-date overrides pin each day's
 *     five dishes for one week.
 *
 * Photos: committed assets in scripts/assets/smoovie/<slug>.jpg. Items with no
 * matching asset seed with image:null (the app shows a placeholder) and are
 * listed at the end.
 *
 * Stock policy: prepared items trackStock:false (made to order — POS blocks
 * sales at qty 0 when tracking, pos.service.ts:482); bottled DRINKS
 * trackStock:true with an opening count of 100.
 *
 * DESTRUCTIVE within the tenant: clears existing smoovie products/categories
 * before writing. Idempotent otherwise. After running:
 *   npx tsx scripts/backfill-product-media.ts smoovie
 *
 * Usage:
 *   cd server && npx tsx scripts/seed-smoovie-menu.ts
 *   cd server && npx tsx scripts/seed-smoovie-menu.ts --dry-run
 *   cd server && npx tsx scripts/seed-smoovie-menu.ts --week-start=2026-07-05
 * `--week-start=YYYY-MM-DD` must be a Sunday; defaults to the next upcoming
 * Sunday (UTC), inclusive of today when today is a Sunday.
 *
 * Requires sheez ADC (GOOGLE_APPLICATION_CREDENTIALS → SA JSON).
 */

import path from 'path';
import fs from 'fs';
import dotenv from 'dotenv';

dotenv.config({ path: path.resolve(__dirname, '..', '.env') });
dotenv.config({ path: path.resolve(__dirname, '..', '..', '.env') });

import { FieldValue } from 'firebase-admin/firestore';
import { Storage } from '@google-cloud/storage';
import { appDb } from '../src/lib/firestore.js';
import { toCents } from '../src/lib/money.js';
import { tenantStorage, DEFAULT_BRANCH_ID } from '../src/lib/tenant-context.js';
import {
  privateLinkService,
  WEEKDAY_KEYS,
  type WeekdayKey,
} from '../src/services/private-link.service.js';

const TENANT_SLUG = 'smoovie';
const ASSETS_DIR = path.resolve(__dirname, 'assets', 'smoovie');
const BUCKET = process.env.SHEEZ_MEDIA_BUCKET || 'sheez-app.firebasestorage.app';
// Smoovie admin uid — owner recorded on the daily-menu private ordering link.
const DAILY_LINK_OWNER_UID = 'ohCGzonlG5Nt3lh6H7TKSX10Bmy2';

const dryRun = process.argv.includes('--dry-run');
const argWeekStart = process.argv.find((a) => a.startsWith('--week-start='))?.split('=')[1];

// ---------------------------------------------------------------------------
// Storage upload (mirrors media.service.ts / seed-crispy-crust.ts)
// ---------------------------------------------------------------------------

let _storage: Storage | null = null;
function storage() {
  if (!_storage) _storage = new Storage();
  return _storage;
}

async function uploadToStorage(localFile: string, objectPath: string, contentType: string): Promise<string> {
  const file = storage().bucket(BUCKET).file(objectPath);
  await file.save(fs.readFileSync(localFile), {
    contentType,
    resumable: false,
    metadata: { cacheControl: 'public, max-age=31536000' },
  });
  try {
    await file.makePublic();
  } catch {
    // uniform bucket-level access — rely on public IAM
  }
  return `https://storage.googleapis.com/${BUCKET}/${encodeURIComponent(objectPath)}`;
}

// ---------------------------------------------------------------------------
// Menu data (prices in GHS)
// ---------------------------------------------------------------------------

interface MenuItem {
  name: string;
  sku: string;
  price: number;
  description: string;
  photo?: string; // asset slug in assets/smoovie/<slug>.jpg
  qty?: number; // implies trackStock:true (bottled drinks)
  privateOnly?: boolean; // hidden from the public storefront; ordered only via a private link
  weekday?: WeekdayKey; // Daily Menu items: which day this dish belongs to
}

interface MenuCategory {
  name: string;
  description: string;
  color: string;
  isBuckets?: boolean; // storefront renders this category as 3L/5L party buckets
  items: MenuItem[];
}

/** Expand one menu line into Small/Medium/Large products sharing a photo. */
function sml(name: string, skuBase: string, prices: [number, number, number], photo: string | undefined, description: string): MenuItem[] {
  const sizes: Array<['Small' | 'Medium' | 'Large', 'S' | 'M' | 'L', number]> = [
    ['Small', 'S', prices[0]],
    ['Medium', 'M', prices[1]],
    ['Large', 'L', prices[2]],
  ];
  return sizes.map(([label, letter, price]) => ({
    name: `${name} (${label})`,
    sku: `${skuBase}${letter}`,
    price,
    photo,
    description,
  }));
}

/** Two-tier variant (Medium/Large — pizzas). */
function ml(name: string, skuBase: string, prices: [number, number], photo: string | undefined, description: string): MenuItem[] {
  return [
    { name: `${name} (Medium)`, sku: `${skuBase}M`, price: prices[0], photo, description },
    { name: `${name} (Large)`, sku: `${skuBase}L`, price: prices[1], photo, description },
  ];
}

/** Soup/stew bucket sizes (3L / 5L). */
function bucket(name: string, skuBase: string, prices: [number, number], photo: string | undefined, description: string): MenuItem[] {
  return [
    { name: `${name} (3L)`, sku: `${skuBase}A`, price: prices[0], photo, description },
    { name: `${name} (5L)`, sku: `${skuBase}B`, price: prices[1], photo, description },
  ];
}

/** Bottled drink — stock-tracked with an opening count. */
const drink = (name: string, sku: string, price: number, photo: string): MenuItem => ({
  name,
  sku,
  price,
  photo,
  qty: 100,
  description: '',
});

/**
 * Daily-menu dish — private-only, tagged with its weekday. Price (GHS) +
 * description come from the July 2026 daily-menu flyers (see
 * update-smoovie-daily-prices.ts, which patches the live data by SKU).
 */
const daily = (
  name: string,
  sku: string,
  weekday: WeekdayKey,
  price: number,
  description: string,
  photo?: string,
): MenuItem => ({
  name,
  sku,
  price,
  description,
  privateOnly: true,
  weekday,
  photo,
});

const MENU: MenuCategory[] = [
  {
    name: 'Boba',
    description: 'Signature boba teas',
    color: '#8B5CF6',
    items: [
      { name: 'Taro-tastic Dream', sku: 'BOB001', price: 50, photo: 'taro-boba', description: 'Taro boba tea.' },
      { name: 'Pinky Boo (Strawberry)', sku: 'BOB002', price: 40, photo: 'strawberry-boba', description: 'Strawberry boba tea.' },
      { name: 'Dɛdɛɛdɛ (Biscoff)', sku: 'BOB003', price: 50, photo: 'biscoff-boba', description: 'Biscoff boba tea.' },
      { name: 'Ahoufe Dua (Mango)', sku: 'BOB004', price: 50, photo: 'mango-boba', description: 'Mango boba tea.' },
    ],
  },
  {
    name: 'Milkshakes',
    description: 'Thick & creamy shakes',
    color: '#F59E0B',
    items: [
      { name: 'Tumtum Broni (Oreo)', sku: 'MLK001', price: 50, photo: 'oreo-milkshake', description: 'Oreo milkshake.' },
      { name: 'Ohyinani Stubborn Proud (Vanilla White Chocolate)', sku: 'MLK002', price: 50, photo: 'white-chocolate-milkshake', description: 'Vanilla white-chocolate milkshake.' },
      { name: 'San Bra Biom (Pistachio, Vanilla)', sku: 'MLK003', price: 50, photo: 'pistachio-milkshake', description: 'Pistachio & vanilla milkshake.' },
      { name: 'Berry Akoma (Strawberry)', sku: 'MLK004', price: 40, photo: 'strawberry-milkshake', description: 'Strawberry milkshake.' },
    ],
  },
  {
    name: 'Smoothies',
    description: 'Fresh fruit smoothies',
    color: '#10B981',
    items: [
      { name: 'Berry Interesting (Mixed Berries)', sku: 'SMO001', price: 50, photo: 'mixed-berry-smoothie', description: 'Mixed berries smoothie.' },
      { name: 'Sunshine Pleaser (Oats, Pineapple, Banana, Ice cream)', sku: 'SMO002', price: 40, photo: 'oats-banana-smoothie', description: 'Oats, pineapple, banana & ice cream.' },
      { name: 'Mango Orgasm (Mango, Apple, Pineapple, Banana)', sku: 'SMO003', price: 40, photo: 'mango-smoothie', description: 'Mango, apple, pineapple & banana.' },
      { name: 'Coconut Blues (Blueberries, Chia seeds)', sku: 'SMO004', price: 40, photo: 'blueberry-chia-smoothie', description: 'Blueberries & chia seeds.' },
      { name: 'Bleu Paradis (Blueberry, Peach)', sku: 'SMO005', price: 40, photo: 'blueberry-peach-smoothie', description: 'Blueberry & peach.' },
    ],
  },
  {
    name: 'Fresh Juices',
    description: 'Pressed daily',
    color: '#F97316',
    items: [
      { name: 'Watermelon', sku: 'JUC001', price: 15, photo: 'watermelon-juice', description: '' },
      { name: 'Pineapple', sku: 'JUC002', price: 15, photo: 'pineapple-juice', description: '' },
      { name: 'Sobolo', sku: 'JUC003', price: 12, photo: 'sobolo', description: 'Hibiscus drink.' },
      { name: 'Yoghurt (Vanilla, Banana, Strawberry, Taro)', sku: 'JUC004', price: 15, photo: 'yoghurt-drink', description: 'Vanilla, banana, strawberry or taro.' },
    ],
  },
  {
    name: 'Sides',
    description: 'Bites and add-ons',
    color: '#EF4444',
    items: [
      { name: 'Spring Rolls (4 pieces)', sku: 'SID001', price: 35, photo: 'spring-rolls', description: '' },
      { name: 'Samosa (4 pieces)', sku: 'SID002', price: 35, photo: 'samosa', description: '' },
      { name: 'Extra Chicken', sku: 'SID003', price: 15, photo: 'grilled-chicken', description: '' },
      { name: 'Chicken wings only', sku: 'SID004', price: 50, photo: 'chicken-wings', description: '' },
      { name: 'Turkey tail only', sku: 'SID005', price: 50, photo: 'grilled-turkey-tail', description: '' },
      { name: 'Extra Wings', sku: 'SID006', price: 12, photo: 'chicken-wings', description: '' },
      { name: 'Extra Salad / Shito', sku: 'SID007', price: 7, photo: 'side-salad', description: '' },
      { name: 'Extra Banku', sku: 'SID008', price: 10, photo: 'banku', description: '' },
      { name: 'Extra Plantain/Yam/Fries', sku: 'SID009', price: 15, photo: 'fried-plantain', description: '' },
      { name: 'Extra Sausage', sku: 'SID010', price: 5, photo: 'sausage', description: '' },
      { name: 'Extra Turkey Tail', sku: 'SID011', price: 15, photo: 'grilled-turkey-tail', description: '' },
      { name: 'Extra Cheese', sku: 'SID012', price: 20, photo: 'cheese', description: '' },
    ],
  },
  {
    name: 'Jollof Rice',
    description: 'Smoky Ghanaian jollof',
    color: '#DC2626',
    items: [
      ...sml('Jollof Rice with Fried or Grilled Chicken', 'JLF001', [60, 80, 100], 'jollof-rice-chicken', ''),
      { name: 'Jollof Rice Spicy Honey Glazed Chicken Wings (4pcs)', sku: 'JLF002', price: 75, photo: 'jollof-rice-wings', description: '' },
      { name: 'Jollof Rice BBQ Turkey Wings (3pcs)', sku: 'JLF003', price: 85, photo: 'jollof-rice-turkey', description: '' },
      { name: 'Jollof Rice with Peppered Goat (4pcs)', sku: 'JLF004', price: 80, photo: 'jollof-rice-goat', description: '' },
      ...sml('Assorted Jollof Rice', 'JLF005', [60, 80, 100], 'assorted-jollof', ''),
      { name: 'Jollof Rice with Beef Sauce', sku: 'JLF006', price: 120, photo: 'jollof-rice-beef', description: '' },
      ...sml('Jollof Check Check', 'JLF007', [60, 80, 100], 'check-check', ''),
    ],
  },
  {
    name: 'Fried Rice',
    description: 'Wok-fried favourites',
    color: '#EA580C',
    items: [
      ...sml('Fried Rice with Chicken', 'FRD001', [60, 80, 100], 'fried-rice-chicken', ''),
      { name: 'Fried Rice and Honey Glazed Chicken Wings (4pcs)', sku: 'FRD002', price: 75, photo: 'fried-rice-wings', description: '' },
      { name: 'Fried Rice and BBQ Turkey Wings (3pcs)', sku: 'FRD003', price: 85, photo: 'fried-rice-turkey', description: '' },
      { name: 'Fried Rice with Peppered Goat (4pcs)', sku: 'FRD004', price: 80, photo: 'fried-rice-goat', description: '' },
      ...sml('Assorted Fried Rice', 'FRD005', [60, 80, 100], 'assorted-fried-rice', ''),
      { name: 'Fried Rice with Beef Sauce', sku: 'FRD006', price: 120, photo: 'fried-rice-beef', description: '' },
      ...sml('Check Check', 'FRD007', [60, 80, 100], 'check-check', ''),
    ],
  },
  {
    name: 'Chips & Fries',
    description: 'Yam chips and fries',
    color: '#B45309',
    items: [
      { name: 'French Fries with Chicken', sku: 'CHP001', price: 70, photo: 'fries-chicken', description: '' },
      { name: 'Yam Chips with Smoovie Special T.', sku: 'CHP002', price: 80, photo: 'yam-chips', description: '' },
      { name: 'Yam Chips with BBQ Wings (4pcs)', sku: 'CHP003', price: 70, photo: 'yam-chips-wings', description: '' },
      { name: 'Yam Chips with Turkey Wings (3pcs)', sku: 'CHP004', price: 75, photo: 'yam-chips-turkey', description: '' },
    ],
  },
  {
    name: 'Noodles & Pasta',
    description: 'Noodles and spaghetti',
    color: '#D97706',
    items: [
      ...sml('Assorted Noodles', 'NDL001', [60, 80, 100], 'assorted-noodles', ''),
      { name: 'Seafood Noodles', sku: 'NDL002', price: 190, photo: 'seafood-noodles', description: '' },
      ...sml('Assorted Spaghetti', 'NDL003', [60, 80, 100], 'spaghetti', ''),
    ],
  },
  {
    name: 'Specials',
    description: 'House specials',
    color: '#BE185D',
    items: [
      { name: 'Beef/Chicken Shawarma', sku: 'SPC001', price: 60, photo: 'shawarma', description: '' },
      { name: 'Beef/Chicken Burger', sku: 'SPC002', price: 60, photo: 'burger', description: '' },
      { name: 'Mixed Shawarma', sku: 'SPC003', price: 70, photo: 'shawarma', description: '' },
      ...ml('Loaded Fries', 'SPC004', [100, 120], 'loaded-fries', ''),
    ],
  },
  {
    name: 'Pizza',
    description: 'Stone-baked pizzas',
    color: '#C2410C',
    items: [
      ...ml('All Season', 'PIZ001', [80, 120], 'all-season-pizza', 'Beef, chicken, sausage, minced meat, mushrooms.'),
      ...ml('Meatlovers', 'PIZ002', [80, 120], 'meat-lovers-pizza', 'Beef, chicken, ham, bacon, sweet corn, sausage.'),
      ...ml('Beef Tuna Margherita', 'PIZ003', [80, 120], 'tuna-pizza', 'Savoury beef, tuna flakes, mushrooms, black olives.'),
      ...ml('BBQ Lovers', 'PIZ004', [100, 120], 'bbq-pizza', 'BBQ sauce, pork, bacon, minced meat, black pea.'),
      ...ml('Smoovie Special Quesadillas', 'PIZ005', [80, 120], 'quesadillas', 'Grilled chicken, minced meat, tossed onions.'),
    ],
  },
  {
    name: 'Drinks',
    description: 'Bottled & canned',
    color: '#3B82F6',
    items: [
      drink('Coke', 'DRK001', 10, 'coke'),
      drink('Fanta', 'DRK002', 10, 'fanta'),
      drink('Sprite', 'DRK003', 10, 'sprite'),
      drink('Fanta Lemon', 'DRK004', 10, 'fanta-lemon'),
      drink('Fanta Cocktail', 'DRK005', 10, 'fanta-cocktail'),
      drink('Bb Cocktail', 'DRK006', 20, 'bb-cocktail'),
      drink('Alvaro', 'DRK007', 12, 'alvaro'),
      drink('Darling Lemon', 'DRK008', 10, 'darling-lemon'),
      drink('Guinness Malt', 'DRK009', 12, 'guinness-malt'),
      drink('Beta Malt', 'DRK010', 10, 'beta-malt'),
      drink('Star', 'DRK011', 17, 'star-beer'),
      drink('Club', 'DRK012', 15, 'club-beer'),
      drink('Guinness', 'DRK013', 15, 'guinness'),
      drink('Ceres 1 Litre', 'DRK014', 40, 'ceres-juice'),
      drink('Vody', 'DRK015', 30, 'vody'),
      drink('Tampico', 'DRK016', 15, 'tampico'),
      drink('Smirnoff', 'DRK017', 20, 'smirnoff'),
      drink('Shandy', 'DRK018', 15, 'shandy'),
      drink('Savannah', 'DRK019', 30, 'savannah'),
      drink('Panache', 'DRK020', 25, 'panache'),
      drink('Origin', 'DRK021', 13, 'origin-beer'),
      drink('Kiss Vody', 'DRK022', 30, 'kiss-vody'),
      drink('Kiss', 'DRK023', 30, 'kiss-drink'),
      drink('Hunters', 'DRK024', 30, 'hunters'),
      drink('Heineken', 'DRK025', 30, 'heineken'),
      drink('Gulder', 'DRK026', 16, 'gulder'),
    ],
  },
  {
    name: 'Soups & Stew Buckets',
    description: 'Party-size 3L & 5L buckets',
    color: '#4D7C0F',
    isBuckets: true,
    items: [
      ...bucket('Palava Sauce', 'SOU001', [350, 700], 'palava-sauce', 'Cow meat, salmon, wele.'),
      ...bucket('Cowleg Tomato Stew', 'SOU002', [400, 800], 'tomato-stew', 'Cow meat / cow tail.'),
      ...bucket('Cabbage Stew', 'SOU003', [350, 700], 'cabbage-stew', 'Chicken and beef.'),
      ...bucket('Goat Meat Stew', 'SOU004', [400, 800], 'goat-stew', ''),
      ...bucket('Cow Meat Stew', 'SOU005', [350, 700], 'beef-stew', ''),
      ...bucket('Fish Stew', 'SOU006', [350, 700], 'fish-stew', ''),
      ...bucket('Okro Soup', 'SOU007', [500, 800], 'okro-soup', 'Cow meat, crabs, wele, salmon, tuna, tilapia.'),
      ...bucket('Groundnut Soup', 'SOU008', [500, 800], 'groundnut-soup', 'Chicken wings / cow meat, salmon, akwabi, amane, tuna, towel.'),
      ...bucket('Palmnut Soup', 'SOU009', [500, 800], 'palmnut-soup', 'Cow leg, salmon, towel/salted beef.'),
      ...bucket('Dry Fish Light Soup', 'SOU010', [500, 800], 'light-soup', 'Tuna, akwabi, tilapia, tolobeef, akosombo.'),
      ...bucket('Dry Fish Palm Soup', 'SOU011', [500, 800], 'palmnut-soup', 'Tuna, akwabi, tilapia, tolobeef, akosombo.'),
      ...bucket('Meat Light Soup', 'SOU012', [500, 800], 'light-soup', 'Goat meat, salted beef.'),
      ...bucket('Chicken Light Soup', 'SOU013', [500, 800], 'chicken-soup', 'Steamed chicken.'),
      ...bucket('Green Soup', 'SOU014', [500, 800], 'green-soup', 'Crab, snail, akosombo, salted beef, bush meat.'),
      { name: 'Jollof Rice with Goat Meat', sku: 'SOU015', price: 500, photo: 'assorted-jollof', description: 'Party-size bucket.' },
      { name: 'Fried Chicken', sku: 'SOU016', price: 400, photo: 'fried-chicken-bucket', description: 'Party-size bucket.' },
    ],
  },
  {
    name: 'Daily Menu',
    description: 'Rotating daily specials (private ordering link)',
    color: '#0E7490',
    items: [
      // Sunday
      daily('Banku with Okro Stew', 'DLYSUN1', 'SUN', 60, 'Wele, crab, salmon & beef', 'banku-okro'),
      daily('Fufu and Light Soup', 'DLYSUN2', 'SUN', 100, 'Goat or chicken, with salmon or dry fish', 'fufu-light-soup'),
      daily('Konkonte and Groundnut Soup', 'DLYSUN3', 'SUN', 60, 'Cow meat, chicken wings & yamuade', 'konkonte'),
      daily('Emotuo and Palm Nut Soup', 'DLYSUN4', 'SUN', 100, 'Goat, salmon, dry fish, amane & chicken', 'omotuo'),
      daily('Mpotompoto', 'DLYSUN5', 'SUN', 60, 'No meat — cocoyam mash'),
      // Monday
      daily('Plain Rice and Chicken Stew', 'DLYMON1', 'MON', 60, 'Chicken, with boiled egg & sausage', 'rice-stew'),
      daily('Fried Rice and Honey-Glazed Chicken Wings', 'DLYMON2', 'MON', 60, 'Honey-glazed chicken wings', 'fried-rice-wings'),
      daily('Fufu and Light Soup', 'DLYMON3', 'MON', 100, 'Goat or chicken, with salmon or dry fish', 'fufu-light-soup'),
      daily('Boiled Yam and Egg Stew', 'DLYMON4', 'MON', 60, 'Salmon, sausage & chicken'),
      daily('Banku and Grilled Tilapia', 'DLYMON5', 'MON', 100, 'Grilled tilapia', 'banku-tilapia'),
      // Tuesday
      daily('Jollof Rice and Grilled Chicken', 'DLYTUE1', 'TUE', 60, 'Grilled chicken', 'jollof-rice-chicken'),
      daily('Konkonte and Groundnut Soup', 'DLYTUE2', 'TUE', 60, 'Cow meat, chicken wings & yamuade', 'konkonte'),
      daily('Waakye', 'DLYTUE3', 'TUE', 60, 'Wele, cow meat & boiled egg'),
      daily('Plain Rice and Goat Meat Stew', 'DLYTUE4', 'TUE', 60, 'Goat meat, with boiled egg', 'rice-stew'),
      daily('Fried Plantain and Beans Stew', 'DLYTUE5', 'TUE', 60, 'Poku, boiled egg, salmon & cow meat', 'red-red'),
      // Wednesday
      daily('Plain Rice and Chicken Sauce', 'DLYWED1', 'WED', 60, 'Chicken', 'rice-stew'),
      daily('TZ and Ayoyo', 'DLYWED2', 'WED', 60, 'Beef & yamuade', 'tz-ayoyo'),
      daily('Fried Rice and Beef Sauce', 'DLYWED3', 'WED', 60, 'Beef', 'fried-rice-beef'),
      daily('Fufu and Palm Nut Soup', 'DLYWED4', 'WED', 100, 'Goat, salmon, dry fish, amane & chicken', 'palmnut-soup'),
      daily('Omotuo and Groundnut Soup', 'DLYWED5', 'WED', 60, 'Cow meat, chicken wings, salmon & yamuade', 'omotuo'),
      // Thursday
      daily('Assorted Spaghetti', 'DLYTHU1', 'THU', 60, 'Chicken, beef & sausage', 'spaghetti'),
      daily('Banku and Okro', 'DLYTHU2', 'THU', 60, 'Wele, crab, salmon & beef', 'banku-okro'),
      daily('Ampesi and Kontomire Abom', 'DLYTHU3', 'THU', 60, 'Salmon, pear & boiled egg', 'ampesi'),
      daily('Cocoyam and Garden Eggs Abom', 'DLYTHU4', 'THU', 60, 'Salmon, pear & boiled egg', 'garden-egg-stew'),
      daily('Fried Rice with BBQ Wings and Turkey Tail', 'DLYTHU5', 'THU', 60, 'BBQ wings & turkey tail', 'fried-rice-turkey'),
      // Friday
      daily('Zongo Rice', 'DLYFRI1', 'FRI', 60, 'Wele, cow meat & boiled egg', 'zongo-rice'),
      daily('Plain Rice and Palava Sauce', 'DLYFRI2', 'FRI', 60, 'Salmon & boiled egg', 'palava-sauce'),
      daily('Fante Kenkey with Turkey Tail', 'DLYFRI3', 'FRI', 60, 'Fried egg & turkey tail', 'kenkey'),
      daily('Fufu and Green Soup', 'DLYFRI4', 'FRI', 100, 'Snail, crab, dry fish & cow meat', 'fufu-green-soup'),
      daily('Boiled Yam and Palava Sauce', 'DLYFRI5', 'FRI', 60, 'Salmon, boiled egg & beef', 'palava-sauce'),
      // Saturday
      daily('Ga Kenkey', 'DLYSAT1', 'SAT', 60, 'Fried fish & chicken', 'kenkey'),
      daily('Fufu and Tilapia Light Soup', 'DLYSAT2', 'SAT', 100, 'Tilapia, tolobeef & dry fish', 'fufu-light-soup'),
      daily('Fufu and Palm Nut Soup', 'DLYSAT3', 'SAT', 100, 'Goat, salmon, dry fish, amane & chicken', 'palmnut-soup'),
      daily('Waakye', 'DLYSAT4', 'SAT', 60, 'Wele, cow meat & boiled egg'),
      daily('Fried Rice and Grilled Chicken', 'DLYSAT5', 'SAT', 60, 'Grilled chicken', 'fried-rice-chicken'),
    ],
  },
];

const DRINK_CATEGORIES = new Set(['Boba', 'Milkshakes', 'Smoothies', 'Fresh Juices', 'Drinks']);
// Bulk/sharing categories get their own main category so the POS drill-down
// (settings.posGroupedMenu, enabled for this tenant) shows Food · Drinks ·
// Party Packs.
const PARTY_CATEGORIES = new Set(['Soups & Stew Buckets']);
const groupOf = (categoryName: string) =>
  DRINK_CATEGORIES.has(categoryName) ? 'Drinks' : PARTY_CATEGORIES.has(categoryName) ? 'Party Packs' : 'Food';

// ---------------------------------------------------------------------------
// Daily-menu week seeding
// ---------------------------------------------------------------------------

function isoFromUTC(d: Date): string {
  const y = d.getUTCFullYear();
  const m = String(d.getUTCMonth() + 1).padStart(2, '0');
  const day = String(d.getUTCDate()).padStart(2, '0');
  return `${y}-${m}-${day}`;
}

function addDaysISO(dateStr: string, days: number): string {
  const base = new Date(`${dateStr}T00:00:00Z`);
  base.setUTCDate(base.getUTCDate() + days);
  return isoFromUTC(base);
}

/** `--week-start` if given (must be a Sunday), else the next upcoming Sunday (UTC, today-inclusive). */
function computeWeekStart(): string {
  if (argWeekStart) {
    if (!/^\d{4}-\d{2}-\d{2}$/.test(argWeekStart)) {
      throw new Error(`--week-start must be YYYY-MM-DD, got "${argWeekStart}"`);
    }
    const t = Date.parse(`${argWeekStart}T00:00:00Z`);
    if (Number.isNaN(t)) throw new Error(`--week-start is not a real date: "${argWeekStart}"`);
    if (new Date(t).getUTCDay() !== 0) throw new Error(`--week-start must be a Sunday: "${argWeekStart}"`);
    return argWeekStart;
  }
  const now = new Date();
  const today = new Date(Date.UTC(now.getUTCFullYear(), now.getUTCMonth(), now.getUTCDate()));
  const addDays = (7 - today.getUTCDay()) % 7; // 0 when today is Sunday
  today.setUTCDate(today.getUTCDate() + addDays);
  return isoFromUTC(today);
}

/**
 * Ensure a "Smoovie Daily Menu" private link and pin each day of the target
 * week to its five daily dishes via per-date overrides. privateLinkService uses
 * the tenant AsyncLocalStorage context, so it runs inside tenantStorage.run.
 */
async function seedDailyWeek(tenantId: string, menuIdsByWeekday: Record<WeekdayKey, string[]>) {
  const weekStart = computeWeekStart();
  console.log(`\n📅 Daily-menu week seed — week start (Sunday, UTC): ${weekStart}`);

  await tenantStorage.run(
    {
      tenantId,
      tenantSlug: TENANT_SLUG,
      branchId: DEFAULT_BRANCH_ID,
      branchIds: [],
      allBranches: true,
    } as Parameters<typeof tenantStorage.run>[0],
    async () => {
      const existing = (await privateLinkService.list()).find((l) => l.name === 'Smoovie Daily Menu');
      let linkId: string;
      if (existing) {
        linkId = existing.id;
        console.log(`   = reusing private link "Smoovie Daily Menu" → ${linkId}`);
      } else if (dryRun) {
        linkId = 'dry-link';
        console.log('   + would create private link "Smoovie Daily Menu"');
      } else {
        const created = await privateLinkService.create({ name: 'Smoovie Daily Menu' }, DAILY_LINK_OWNER_UID);
        linkId = created.id;
        console.log(`   + created private link "Smoovie Daily Menu" → ${linkId}`);
      }

      for (let i = 0; i < 7; i++) {
        const wk = WEEKDAY_KEYS[i];
        const date = addDaysISO(weekStart, i);
        const ids = menuIdsByWeekday[wk];
        if (!dryRun) {
          await privateLinkService.setOverride(linkId, date, { enabled: true, menuProductIds: ids });
        }
        console.log(`   ${date} ${wk}: ${ids.length} dishes`);
      }
    },
  );
}

// ---------------------------------------------------------------------------

async function clearCollection(col: FirebaseFirestore.CollectionReference): Promise<number> {
  const snap = await col.get();
  if (dryRun) return snap.docs.length;
  let removed = 0;
  for (let i = 0; i < snap.docs.length; i += 400) {
    const batch = col.firestore.batch();
    for (const d of snap.docs.slice(i, i + 400)) batch.delete(d.ref);
    await batch.commit();
    removed += Math.min(400, snap.docs.length - i);
  }
  return removed;
}

async function main() {
  const db = appDb();

  const tenantSnap = await db.collection('tenants').where('slug', '==', TENANT_SLUG).limit(1).get();
  if (tenantSnap.empty) {
    console.error(`Tenant "${TENANT_SLUG}" not found. Run provision-smoovie.ts first.`);
    process.exit(1);
  }
  const tenantId = tenantSnap.docs[0].id;
  const root = db.collection('tenants').doc(tenantId);
  console.log(`🌱 Seeding Smoovie menu → tenants/${tenantId}${dryRun ? ' (DRY RUN — no writes)' : ''}\n`);

  // 1. Brand logo → Storage + settings/store (+ buckets storefront toggle) + tenant mirror.
  if (dryRun) {
    console.log('🏪 [dry-run] would upload logo + set settings/store { logo, publicShowBuckets: true, modifiersEnabled: false }');
  } else {
    const logoUrl = await uploadToStorage(
      path.join(ASSETS_DIR, 'logo.png'),
      `${TENANT_SLUG}/branding/logo.png`,
      'image/png',
    );
    await root.collection('settings').doc('store').set(
      { logo: logoUrl, publicShowBuckets: true, modifiersEnabled: false, updatedAt: FieldValue.serverTimestamp() },
      { merge: true },
    );
    await root.set({ logo: logoUrl, updatedAt: FieldValue.serverTimestamp() }, { merge: true });
    console.log('🏪 Logo uploaded + linked; publicShowBuckets on, modifiers off');
  }

  // 2. Clear any existing menu.
  const removedProducts = await clearCollection(root.collection('products'));
  const removedCategories = await clearCollection(root.collection('categories'));
  console.log(`🧹 ${dryRun ? 'would clear' : 'cleared'} ${removedProducts} products, ${removedCategories} categories`);

  // 3. Upload photos that exist in the assets dir; track the missing ones.
  const photoSlugs = [...new Set(MENU.flatMap((c) => c.items).map((i) => i.photo).filter((s): s is string => !!s))];
  const uploaded: Record<string, string> = {};
  const missing: string[] = [];
  for (const slug of photoSlugs) {
    const localFile = path.join(ASSETS_DIR, `${slug}.jpg`);
    if (!fs.existsSync(localFile)) {
      missing.push(slug);
      continue;
    }
    if (!dryRun) {
      uploaded[slug] = await uploadToStorage(localFile, `${TENANT_SLUG}/products/${slug}.jpg`, 'image/jpeg');
      console.log(`   ↑ ${slug}.jpg`);
    }
  }
  const presentPhotos = photoSlugs.length - missing.length;
  console.log(`📷 ${dryRun ? 'would upload' : 'uploaded'} ${dryRun ? presentPhotos : Object.keys(uploaded).length}/${photoSlugs.length} photos`);

  // 4. Categories.
  const cats: Record<string, { id: string; name: string; color: string }> = {};
  for (let i = 0; i < MENU.length; i++) {
    const c = MENU[i];
    const ref = root.collection('categories').doc();
    if (!dryRun) {
      await ref.set({
        name: c.name,
        description: c.description,
        color: c.color,
        sortOrder: i,
        isActive: true,
        isBuckets: c.isBuckets ?? false,
        group: groupOf(c.name),
        createdAt: FieldValue.serverTimestamp(),
        updatedAt: FieldValue.serverTimestamp(),
      });
    }
    cats[c.name] = { id: ref.id, name: c.name, color: c.color };
  }
  console.log(`✅ ${dryRun ? 'would create' : 'created'} categories (${MENU.length})`);

  // 5. Products. Capture Daily Menu product ids per weekday for the week seed.
  const menuIdsByWeekday = {} as Record<WeekdayKey, string[]>;
  for (const wk of WEEKDAY_KEYS) menuIdsByWeekday[wk] = [];
  let productCount = 0;
  for (const c of MENU) {
    const cat = cats[c.name];
    for (const item of c.items) {
      const tracked = item.qty != null; // bottled drinks only
      const ref = root.collection('products').doc();
      if (!dryRun) {
        await ref.set({
          name: item.name,
          nameLower: item.name.toLowerCase(),
          sku: item.sku,
          skuLower: item.sku.toLowerCase(),
          barcode: null,
          barcodeLower: null,
          description: item.description || null,
          costPriceCents: toCents(item.price),
          sellingPriceCents: toCents(item.price),
          quantity: tracked ? item.qty! : 0,
          minStock: tracked ? 5 : 0,
          trackStock: tracked,
          categoryId: cat.id,
          categoryName: cat.name,
          categoryColor: cat.color,
          isActive: true,
          giftOnly: false,
          privateOnly: item.privateOnly ?? false,
          image: item.photo ? uploaded[item.photo] ?? null : null,
          createdAt: FieldValue.serverTimestamp(),
          updatedAt: FieldValue.serverTimestamp(),
        });
      }
      if (item.weekday) menuIdsByWeekday[item.weekday].push(ref.id);
      productCount++;
    }
  }
  console.log(`✅ ${dryRun ? 'would create' : 'created'} products (${productCount})`);

  // 6. Daily-menu week seed (private link + per-date overrides).
  await seedDailyWeek(tenantId, menuIdsByWeekday);

  if (missing.length) {
    console.log(`\n⚠️  ${missing.length} photo assets missing (products seeded with image:null):`);
    console.log('   ' + missing.join(', '));
  }
  console.log(`\n🎉 Smoovie seeding complete${dryRun ? ' (DRY RUN — nothing written)' : ''}!`);
  if (!dryRun) console.log('Next: npx tsx scripts/backfill-product-media.ts smoovie');
}

main().catch((err) => {
  console.error('❌ Seed failed:', err);
  process.exit(1);
});
