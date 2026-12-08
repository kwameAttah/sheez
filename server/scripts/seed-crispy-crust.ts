#!/usr/bin/env tsx
/**
 * Seed script for the Crispy Crust tenant (Firestore).
 *
 * Loads the REAL Crispy Crust menu — food ("Crispy Menu.pdf") + drinks
 * ("updated-Crispy Crust — Drinks (Maison).pdf") — into the tenant's Firestore
 * subcollections: 17 categories and 77 products with Ghana-Cedi prices.
 * Dish photos extracted from the food PDF (server/scripts/assets/crispy-crust/*.jpg)
 * are uploaded to Firebase Storage and attached to the matching products; items
 * without a real photo fall back to a generic stock image.
 *
 * This REPLACES any existing products/categories for the tenant (it previously
 * held placeholder pizza data) — both subcollections are cleared and reseeded.
 *
 * Data model (matches server/src/services/{product,category}.service.ts):
 *   tenants/{tenantId}/categories/{id}  { name, description, color, sortOrder, isActive, ... }
 *   tenants/{tenantId}/products/{id}    { name, nameLower, sku, skuLower, ...,
 *                                         costPriceCents, sellingPriceCents,
 *                                         categoryId, categoryName, categoryColor, image, ... }
 *   Prices are stored in CENTS. Categories are denormalized onto each product.
 *
 * Usage:
 *   cd server && npx tsx scripts/seed-crispy-crust.ts
 *
 * Requires Application Default Credentials for the sheez project with
 * Firestore + Storage write access, e.g.
 *   GOOGLE_APPLICATION_CREDENTIALS=<sheez service-account.json>
 *   (or `gcloud auth application-default login`).
 * Optional: SHEEZ_MEDIA_BUCKET (defaults to sheez-app.firebasestorage.app),
 *           FIRESTORE_DB_ID (defaults to "default").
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

const TENANT_SLUG = 'crispy-crust';
const ASSETS_DIR = path.resolve(__dirname, 'assets', 'crispy-crust');
const BUCKET = process.env.SHEEZ_MEDIA_BUCKET || 'sheez-app.firebasestorage.app';

// Generic stock fallbacks (valid Unsplash IDs already used by the other tenant
// seeds) for items that don't have a real photo extracted from the PDF. The 13
// hero dishes below use authentic Crispy Crust photos instead.
const U = (id: string) => `https://images.unsplash.com/photo-${id}?w=400&h=300&fit=crop`;
const STOCK = {
  bread: U('1604382354936-07c5d9983bd3'),
  fries: U('1573080496219-bb080dd4f877'),
  friesSweet: U('1630384060421-cb20d0e0649d'),
  rice: U('1540914124281-342587941389'),
  greens: U('1534940519139-f860fb3c6e38'),
  coleslaw: U('1625938145744-e380515399bf'),
  chicken: U('1561651188-d207bbec4ec3'),
  beef: U('1644672838974-7e3b59dbb3db'),
  meatPlatter: U('1555939594-58d7cb561ad1'),
  grill: U('1615937657715-bc7b4b7962c1'),
  bowl: U('1544025162-d76694265947'),
  soup: U('1512621776951-a57141f2eefd'),
  // Drinks
  cocktail: U('1551024601-bec78aea704b'),
  mocktail: U('1536935338788-846bb9981813'),
  beer: U('1608270586620-248524c67de9'),
  wine: U('1510812431401-41d2bd2722f3'),
  prosecco: U('1592861956120-e524fc739696'),
  tequila: U('1582106245687-cbb466a9f07f'),
  liquor: U('1569529465841-dfecdab7503b'),
  cola: U('1554866585-cd94860890b7'),
  sprite: U('1625772299848-391b6a87d7b3'),
  malt: U('1558642452-9d2a7deb7f62'),
  juice: U('1621263764928-df1444c5e859'),
  energy: U('1622543925917-763c34d1a86e'),
  water: U('1548839140-29a749e1cf4d'),
};

// ---------------------------------------------------------------------------
// Firebase Storage upload (mirrors server/src/services/media.service.ts)
// ---------------------------------------------------------------------------

let _storage: Storage | null = null;
function storage() {
  if (!_storage) _storage = new Storage();
  return _storage;
}

/** Upload a local file to gs://<bucket>/<objectPath> and return its public URL.
 *  Idempotent — re-running overwrites the same object. */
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

const uploadProductImage = (slug: string) =>
  uploadToStorage(path.join(ASSETS_DIR, `${slug}.jpg`), `${TENANT_SLUG}/products/${slug}.jpg`, 'image/jpeg');

// ---------------------------------------------------------------------------
// Menu data (prices in GHS, from Crispy Menu.pdf). `photo` names a committed
// asset (real PDF photo, uploaded to Firebase Storage); otherwise `stock` is a
// generic fallback URL. costPrice is set equal to sellingPrice for now.
// ---------------------------------------------------------------------------

interface MenuItem {
  name: string;
  sku: string;
  price: number;
  description: string;
  photo?: string; // asset slug in assets/crispy-crust/<slug>.jpg
  stock?: string; // fallback image URL when no real photo
  qty?: number;
}

interface MenuCategory {
  name: string;
  description: string;
  color: string;
  items: MenuItem[];
}

// Tenant "main category" each category groups under. The drink categories come
// from the Drinks (Maison) menu; everything else is food. Used to set the
// optional `group` field the POS reads for its two-level filter.
const DRINK_CATEGORIES = new Set([
  'Cocktails', 'Mocktails', 'Beer', 'Wine', 'Prosecco', 'Tequila', 'Liquor', 'Soft Drinks',
]);
const groupOf = (categoryName: string) =>
  DRINK_CATEGORIES.has(categoryName) ? 'Drinks' : 'Food';

const MENU: MenuCategory[] = [
  {
    name: 'Breakfast',
    description: 'Hearty morning plates',
    color: '#F59E0B',
    items: [
      { name: 'The Brunch Board', sku: 'BRK001', price: 280, photo: 'the-brunch-board', qty: 20,
        description: 'Chef recommended. Waffles, pancakes, sausages, baked beans, eggs, toast, fruits & drinks. Perfect for 2–3 people.' },
      { name: 'Crispy Classic', sku: 'BRK002', price: 120, photo: 'crispy-classic',
        description: 'Pancakes, omelette, sausages and iced tea.' },
      { name: 'Sunrise Chop Up', sku: 'BRK003', price: 150, photo: 'sunrise-chop-up',
        description: 'Waffles, BBQ chicken, plantain, eggs, drizzle & fruit juice.' },
      { name: 'Kyebɔm', sku: 'BRK004', price: 120, stock: STOCK.bread,
        description: 'Fried eggs in buttered toast, served with milo or tea.' },
    ],
  },
  {
    name: 'Starters',
    description: 'Bites to begin',
    color: '#EF4444',
    items: [
      { name: 'Samosa', sku: 'STR001', price: 70, stock: STOCK.meatPlatter,
        description: '4-piece deep-fried spring rolls filled with minced beef.' },
      { name: 'Suya Tacos', sku: 'STR002', price: 120, stock: STOCK.beef,
        description: 'Tortilla wrap with grilled goat-meat filling, topped with fresh veggies and house sauce.' },
      { name: 'Chicken Wings', sku: 'STR003', price: 80, photo: 'chicken-wings',
        description: 'Oven-grilled chicken wings — spicy, BBQ or honey glazed.' },
      { name: 'Kelewele Aioli', sku: 'STR004', price: 90, stock: STOCK.friesSweet,
        description: 'Fried spicy soft plantain with aioli sauce.' },
    ],
  },
  {
    name: 'Salads',
    description: 'Fresh garden salads',
    color: '#10B981',
    items: [
      { name: 'Crispy Potato Salad', sku: 'SLD001', price: 110, stock: STOCK.coleslaw,
        description: 'Potato, soft-boiled eggs, carrot and onions mixed with mayonnaise.' },
      { name: 'Chicken Salad', sku: 'SLD002', price: 100, photo: 'chicken-salad',
        description: 'Grilled chicken breast, fresh garden lettuce, onions, carrots and cucumber.' },
      { name: 'Tuna-Egg Salad', sku: 'SLD003', price: 100, photo: 'tuna-egg-salad',
        description: 'Lettuce, macaroni, onions, tomatoes, cucumber, baked beans, mayonnaise, carrot, tuna and soft-boiled eggs.' },
      { name: 'Avocado & Egg Salad', sku: 'SLD004', price: 100, stock: STOCK.greens,
        description: 'Ripe avocado and soft-boiled egg salad, salad cream with notes of lemon.' },
    ],
  },
  {
    name: 'Extras',
    description: 'Sides and add-ons',
    color: '#6B7280',
    items: [
      { name: 'Banku', sku: 'EXT001', price: 10, stock: STOCK.bread, qty: 100,
        description: 'A ball of banku.' },
      { name: 'French Fries', sku: 'EXT002', price: 50, stock: STOCK.fries, qty: 80,
        description: 'Crispy golden french fries.' },
      { name: 'Fried Sweet Potatoes', sku: 'EXT003', price: 60, stock: STOCK.friesSweet, qty: 70,
        description: 'Fried sweet potato wedges.' },
      { name: 'Jollof Rice', sku: 'EXT004', price: 60, photo: 'jollof-rice', qty: 80,
        description: 'Classic Ghanaian jollof rice.' },
      { name: 'Crispy Fried Rice', sku: 'EXT005', price: 60, stock: STOCK.rice, qty: 80,
        description: 'House special fried rice.' },
      { name: 'Plain Rice', sku: 'EXT006', price: 60, stock: STOCK.rice, qty: 80,
        description: 'Steamed white rice.' },
      { name: 'Yam Chips', sku: 'EXT007', price: 60, stock: STOCK.fries, qty: 70,
        description: 'Crispy fried yam chips.' },
      { name: 'Boiled Yam', sku: 'EXT008', price: 50, stock: STOCK.bread, qty: 70,
        description: 'Soft boiled yam.' },
    ],
  },
  {
    name: 'Chef Special',
    description: 'Signature Crispy Crust plates',
    color: '#DC2626',
    items: [
      { name: 'Tomato Egg Stew', sku: 'CHF001', price: 110, stock: STOCK.meatPlatter,
        description: 'Flavorful egg stew simmered in a spiced tomato base, served with perfectly fried fish.' },
      { name: 'Pork Feet Stew', sku: 'CHF002', price: 100, stock: STOCK.meatPlatter,
        description: 'Slow-cooked pork-feet stew in a rich, spiced Afro-fusion sauce. Best with fluffy rice or soft banku.' },
      { name: 'Spicy Wele Sauce', sku: 'CHF003', price: 90, stock: STOCK.meatPlatter,
        description: 'Tender cow skin cut into pieces in a spicy sauce, best paired with plain fluffy rice and two boiled eggs.' },
    ],
  },
  {
    name: 'Mains',
    description: 'Full-plate mains',
    color: '#D97706',
    items: [
      { name: 'Crispy Chicken Teriyaki Bowl', sku: 'MNS001', price: 150, photo: 'crispy-chicken-teriyaki-bowl',
        description: 'Grilled chicken glazed in house teriyaki sauce over steamed rice with sautéed vegetables and a sesame finish.' },
      { name: 'Spicy Fried Chicken', sku: 'MNS002', price: 100, photo: 'spicy-fried-chicken',
        description: 'Juicy fried chicken in pepper sauce with a side of mini salad and rice of your choice.' },
      { name: 'Pork', sku: 'MNS003', price: 120, stock: STOCK.meatPlatter,
        description: 'Juicy pork meat with a side of your choice (jollof, fried rice or banku).' },
      { name: 'Goat Suya', sku: 'MNS004', price: 130, stock: STOCK.grill,
        description: 'Charcoal-grilled suya goat meat, seasoned and cut in cubes with veggies on the side.' },
      { name: 'Banku & Tilapia', sku: 'MNS005', price: 130, stock: STOCK.meatPlatter,
        description: 'Seasoned fried tilapia served with banku, chilli sauce and shito.' },
      { name: 'Turkey Wings', sku: 'MNS006', price: 120, stock: STOCK.chicken,
        description: 'Turkey seasoned to perfection and deep fried, with a side of your choice (jollof, fried rice or banku).' },
      { name: 'Lamb Chops', sku: 'MNS007', price: 150, stock: STOCK.grill,
        description: 'Pan-seared lamb chops marinated in house seasoning, with a side of your choice.' },
    ],
  },
  {
    name: 'Authentic Ghanaian',
    description: 'Local classics',
    color: '#B45309',
    items: [
      { name: 'Palava Sauce', sku: 'GHA001', price: 140, photo: 'palava-sauce',
        description: 'Cocoyam leaves simmered in a flavorful palm-oil sauce with meat and boiled eggs. Paired with yam, plantain or rice.' },
      { name: 'Garden Egg Stew', sku: 'GHA002', price: 110, stock: STOCK.meatPlatter,
        description: 'Mashed garden eggs simmered in vegetable oil with tomatoes, eggs, onions and spices. Paired with yam and red fish.' },
      { name: 'Etor', sku: 'GHA003', price: 100, photo: 'etor',
        description: 'Mashed semi-ripe plantain with pepper, groundnut, onions and red oil. Served with boiled eggs and avocado or sausages.' },
      { name: 'Banku & Okro Stew', sku: 'GHA004', price: 100, stock: STOCK.soup,
        description: 'Smooth fermented banku with a rich okro stew loaded with tender beef, wele and fresh crab.' },
    ],
  },
  {
    name: 'Pasta & Sauces',
    description: 'Pasta and saucy plates',
    color: '#8B5CF6',
    items: [
      { name: 'Beef Sauce', sku: 'PST001', price: 120, stock: STOCK.beef,
        description: 'Beef sautéed in a rich, savory sauce with fresh mixed vegetables.' },
      { name: 'Beef Noodles', sku: 'PST002', price: 90, photo: 'beef-noodles',
        description: 'Fettuccine noodles stir-fried with tender beef strips and crisp vegetables in a rich spicy sauce.' },
      { name: 'Chicken Stew', sku: 'PST003', price: 110, photo: 'chicken-stew',
        description: 'Tender chicken simmered in a rich, flavorful tomato stew, slow-cooked with spices.' },
      { name: 'Cabbage Stew', sku: 'PST004', price: 130, stock: STOCK.greens,
        description: 'Tender cabbage simmered in a rich, savory stew with chunky vegetables and aromatic spices.' },
      { name: 'Turkey Stew', sku: 'PST005', price: 120, stock: STOCK.chicken,
        description: 'Succulent turkey pieces simmered in a rich, aromatic stew.' },
    ],
  },
  {
    name: 'Weekends Only',
    description: 'Available on weekends',
    color: '#3B82F6',
    items: [
      { name: 'Rice Balls & Groundnut / Palmnut Soup', sku: 'WKD001', price: 120, stock: STOCK.soup,
        description: 'Hand-rolled rice balls with your choice of rich groundnut or flavorful palmnut soup and tender protein.' },
      { name: 'Kokonte & Groundnut / Palmnut Soup', sku: 'WKD002', price: 120, stock: STOCK.soup,
        description: 'Smooth, earthy kokonte paired with thick, nutty groundnut or palmnut soup and well-seasoned protein.' },
    ],
  },

  // ---- Drinks Menu (Bar & Cellar) ----
  {
    name: 'Cocktails',
    description: 'Signature cocktails',
    color: '#DB2777',
    items: [
      { name: "Bee's Nest", sku: 'COC001', price: 80, stock: STOCK.cocktail, description: 'Gin-based signature cocktail.' },
      { name: 'Skinny Spritz', sku: 'COC002', price: 80, stock: STOCK.cocktail, description: 'Vodka-based cocktail.' },
      { name: 'Crispy Sunrise', sku: 'COC003', price: 80, stock: STOCK.cocktail, description: 'Vodka-based cocktail.' },
      { name: 'Blue Lagoon', sku: 'COC004', price: 80, stock: STOCK.cocktail, description: 'Gin-based cocktail.' },
    ],
  },
  {
    name: 'Mocktails',
    description: 'Alcohol-free mixes',
    color: '#F472B6',
    items: [
      { name: 'Shirley Temple', sku: 'MOC001', price: 70, stock: STOCK.mocktail, description: 'Classic alcohol-free mocktail.' },
      { name: 'Crispy Sunrise (Mocktail)', sku: 'MOC002', price: 70, stock: STOCK.mocktail, description: 'Alcohol-free Crispy Sunrise.' },
      { name: 'Blue Lagoon (Mocktail)', sku: 'MOC003', price: 70, stock: STOCK.mocktail, description: 'Alcohol-free Blue Lagoon.' },
    ],
  },
  {
    name: 'Beer',
    description: 'Chilled beers',
    color: '#CA8A04',
    items: [
      { name: 'Corona Beer', sku: 'BER001', price: 40, stock: STOCK.beer, qty: 100, description: 'Chilled bottle.' },
      { name: 'Club Beer', sku: 'BER002', price: 30, stock: STOCK.beer, qty: 100, description: 'Chilled bottle.' },
      { name: 'Mini Club', sku: 'BER003', price: 20, stock: STOCK.beer, qty: 100, description: 'Chilled mini bottle.' },
      { name: 'Heineken Beer', sku: 'BER004', price: 40, stock: STOCK.beer, qty: 100, description: 'Chilled bottle.' },
      { name: 'Guinness', sku: 'BER005', price: 30, stock: STOCK.beer, qty: 100, description: 'Chilled bottle.' },
    ],
  },
  {
    name: 'Wine',
    description: 'House & bottled wines',
    color: '#991B1B',
    items: [
      { name: 'House Wine (Glass)', sku: 'WIN001', price: 65, stock: STOCK.wine, description: 'By the glass.' },
      { name: 'Mosketto (Bottle)', sku: 'WIN002', price: 250, stock: STOCK.wine, qty: 24, description: 'Bottle.' },
      { name: 'Vilena (Bottle)', sku: 'WIN003', price: 250, stock: STOCK.wine, qty: 24, description: 'Bottle.' },
      { name: 'Long Mountain (Bottle)', sku: 'WIN004', price: 180, stock: STOCK.wine, qty: 24, description: 'Bottle.' },
      { name: 'Silk & Spice (Bottle)', sku: 'WIN005', price: 300, stock: STOCK.wine, qty: 24, description: 'Bottle.' },
      { name: 'Nederburg (Bottle)', sku: 'WIN006', price: 320, stock: STOCK.wine, qty: 24, description: 'Bottle.' },
      { name: 'Ascondi Agor (Bottle)', sku: 'WIN007', price: 300, stock: STOCK.wine, qty: 24, description: 'Bottle.' },
    ],
  },
  {
    name: 'Prosecco',
    description: 'Sparkling wines',
    color: '#A16207',
    items: [
      { name: 'Freixenet (Bottle)', sku: 'PRO001', price: 380, stock: STOCK.prosecco, qty: 24, description: 'Bottle.' },
      { name: 'Itinera (Bottle)', sku: 'PRO002', price: 480, stock: STOCK.prosecco, qty: 24, description: 'Bottle.' },
    ],
  },
  {
    name: 'Tequila',
    description: 'Per shot',
    color: '#16A34A',
    items: [
      { name: 'Olmeca Tequila', sku: 'TEQ001', price: 35, stock: STOCK.tequila, description: 'Per shot.' },
      { name: 'Agavita Tequila', sku: 'TEQ002', price: 25, stock: STOCK.tequila, description: 'Per shot.' },
    ],
  },
  {
    name: 'Liquor',
    description: 'Per shot',
    color: '#1E3A8A',
    items: [
      { name: 'Jägermeister', sku: 'LIQ001', price: 50, stock: STOCK.liquor, description: 'Per shot.' },
      { name: "Jack Daniel's", sku: 'LIQ002', price: 60, stock: STOCK.liquor, description: 'Per shot.' },
      { name: 'Johnnie Walker', sku: 'LIQ003', price: 40, stock: STOCK.liquor, description: 'Per shot.' },
      { name: 'Johnnie Walker Black Label', sku: 'LIQ004', price: 40, stock: STOCK.liquor, description: 'Per shot.' },
      { name: "Gibbon's", sku: 'LIQ005', price: 50, stock: STOCK.liquor, description: 'Per shot.' },
      { name: 'Fireball', sku: 'LIQ006', price: 30, stock: STOCK.liquor, description: 'Per shot.' },
    ],
  },
  {
    name: 'Soft Drinks',
    description: 'Sodas, water & energy drinks',
    color: '#0EA5E9',
    items: [
      { name: 'Coca-Cola', sku: 'SFT001', price: 30, stock: STOCK.cola, qty: 100, description: 'Chilled bottle.' },
      { name: 'Malt', sku: 'SFT002', price: 30, stock: STOCK.malt, qty: 100, description: 'Chilled malt drink.' },
      { name: 'Sprite', sku: 'SFT003', price: 30, stock: STOCK.sprite, qty: 100, description: 'Chilled bottle.' },
      { name: 'Ceres', sku: 'SFT004', price: 70, stock: STOCK.juice, qty: 60, description: 'Ceres fruit juice.' },
      { name: 'Red Bull', sku: 'SFT005', price: 30, stock: STOCK.energy, qty: 60, description: 'Energy drink.' },
      { name: 'Water (500ml)', sku: 'SFT006', price: 8, stock: STOCK.water, qty: 200, description: 'Bottled water 500ml.' },
      { name: 'Water (750ml)', sku: 'SFT007', price: 20, stock: STOCK.water, qty: 200, description: 'Bottled water 750ml.' },
    ],
  },
];

// ---------------------------------------------------------------------------

/** Delete every doc in a subcollection, in chunks of 400. */
async function clearCollection(col: FirebaseFirestore.CollectionReference): Promise<number> {
  const snap = await col.get();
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

  // 1. Resolve the tenant by slug (resolveTenant.ts uses the same query).
  const tenantSnap = await db.collection('tenants').where('slug', '==', TENANT_SLUG).limit(1).get();
  if (tenantSnap.empty) {
    console.error(`Tenant "${TENANT_SLUG}" not found in Firestore. Provision it first.`);
    process.exit(1);
  }
  const tenantId = tenantSnap.docs[0].id;
  const root = db.collection('tenants').doc(tenantId);
  console.log(`🌱 Seeding Crispy Crust (real menu) → tenants/${tenantId}\n`);

  // 2. Brand logo → Firebase Storage, then store identity + currency + logo.
  //    (The default settings doc is KES / "My Food Store" with no logo.)
  const logoUrl = await uploadToStorage(
    path.join(ASSETS_DIR, 'logo.png'),
    `${TENANT_SLUG}/branding/logo.png`,
    'image/png',
  );
  // merge:true so POS flags / tax settings are preserved.
  await root.collection('settings').doc('store').set(
    {
      name: 'Crispy Crust',
      currency: 'GHS',
      currencySymbol: 'GHS ',
      phone: '054 604 8769 / 059 855 7171',
      email: 'natalie@crispy-crust.com',
      logo: logoUrl,
      receiptHeader: 'Crispy Crust',
      receiptFooter: 'sheez powered by Hirobase',
      updatedAt: FieldValue.serverTimestamp(),
    },
    { merge: true },
  );
  // Also mirror the logo onto the tenant doc (super-admin tenant view uses it).
  await root.set({ logo: logoUrl, updatedAt: FieldValue.serverTimestamp() }, { merge: true });
  console.log('🏪 Store settings set (name + GHS currency + logo)');

  // 3. Clear the existing menu (placeholder pizza data).
  const removedProducts = await clearCollection(root.collection('products'));
  const removedCategories = await clearCollection(root.collection('categories'));
  console.log(`🧹 Cleared ${removedProducts} products, ${removedCategories} categories`);

  // 3. Upload real dish photos to Firebase Storage → slug -> public URL.
  const photoSlugs = MENU.flatMap((c) => c.items).map((i) => i.photo).filter((s): s is string => !!s);
  const uploaded: Record<string, string> = {};
  for (const slug of photoSlugs) {
    uploaded[slug] = await uploadProductImage(slug);
    console.log(`   ↑ ${slug}.jpg`);
  }
  console.log(`📷 Uploaded ${photoSlugs.length} dish photos to gs://${BUCKET}/${TENANT_SLUG}/products/`);

  // 4. Categories (denormalized id/name/color reused on products).
  const cats: Record<string, { id: string; name: string; color: string }> = {};
  for (let i = 0; i < MENU.length; i++) {
    const c = MENU[i];
    const ref = root.collection('categories').doc();
    await ref.set({
      name: c.name,
      description: c.description,
      color: c.color,
      sortOrder: i,
      isActive: true,
      group: groupOf(c.name),
      createdAt: FieldValue.serverTimestamp(),
      updatedAt: FieldValue.serverTimestamp(),
    });
    cats[c.name] = { id: ref.id, name: c.name, color: c.color };
  }
  console.log(`✅ Categories created (${MENU.length})`);

  // 5. Products (full Firestore doc shape — prices in cents, category denormalized).
  let productCount = 0;
  for (const c of MENU) {
    const cat = cats[c.name];
    for (const item of c.items) {
      const image = item.photo ? uploaded[item.photo] : item.stock ?? null;
      await root.collection('products').doc().set({
        name: item.name,
        nameLower: item.name.toLowerCase(),
        sku: item.sku,
        skuLower: item.sku.toLowerCase(),
        barcode: null,
        barcodeLower: null,
        description: item.description,
        costPriceCents: toCents(item.price),
        sellingPriceCents: toCents(item.price),
        quantity: item.qty ?? 50,
        minStock: 8,
        categoryId: cat.id,
        categoryName: cat.name,
        categoryColor: cat.color,
        isActive: true,
        giftOnly: false,
        image,
        createdAt: FieldValue.serverTimestamp(),
        updatedAt: FieldValue.serverTimestamp(),
      });
      productCount++;
    }
  }
  console.log(`✅ Products created (${productCount})`);

  console.log('\n🎉 Crispy Crust seeding complete!');
}

main().catch((err) => {
  console.error('❌ Seed failed:', err);
  process.exit(1);
});
