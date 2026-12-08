#!/usr/bin/env tsx
/**
 * Seed Smoovie's recipes (the product → ingredient/packaging bill-of-materials)
 * from the owner's RECIPE_Mapping_Doc.pdf. For each menu line this creates a
 * `recipes` doc linking the product to the ingredient lines it consumes when
 * sold (e.g. Taro-tastic Dream → 1 boba cup + 1 boba straw + 1 smoovie rubber +
 * 1 boba pearls + 1 sticker), reusing the existing recipe/ingredient machinery.
 *
 * Behaviour (matches the owner's decisions):
 *   1. Ingredients referenced by the doc but not yet in the catalog are
 *      AUTO-CREATED at ₵0 (see AUTO_CREATE) — Drinking straw, Bottle, Minced
 *      meat, Waakye leaf. Any other unresolved name is reported and its line
 *      skipped (guards against a typo silently attaching the wrong ingredient).
 *   2. Products are matched by normalized name against the live catalog. A doc
 *      entry with no match becomes an ORPHAN (name-only) recipe, listed at the
 *      end so the catalog can be reconciled and the orphan re-linked. Price-tier
 *      mains (GHS 60/80/100) map to the (Small)/(Medium)/(Large) products; a
 *      name shared by several products (daily-menu dishes repeated across days)
 *      gets the recipe on every matching product.
 *   3. `--enable-deduction` flips settings/store.ingredientDeductionMode to
 *      FRACTIONAL so sales decrement ingredient stock. SEPARATE from seeding —
 *      run it only after reviewing the dry-run report (esp. the UNIT-MISMATCH
 *      flags: proteins/eggs are stocked by KG/CRATE but the doc counts pieces,
 *      and FRACTIONAL subtracts the raw quantity with no unit conversion).
 *
 * Idempotent: upserts (updates an existing recipe's ingredients rather than
 * 409-ing). DRY RUN by default — pass --commit to write. Resolves the tenant by
 * slug (never hardcodes the id).
 *
 * Usage (from server/):
 *   npx tsx scripts/seed-smoovie-recipes.ts                      # dry run
 *   npx tsx scripts/seed-smoovie-recipes.ts --commit             # write recipes
 *   npx tsx scripts/seed-smoovie-recipes.ts --commit --enable-deduction
 *   npx tsx scripts/seed-smoovie-recipes.ts --tenant=<id> --commit
 *
 * Requires sheez ADC (owusuphilip98@gmail.com).
 */

import path from 'path';
import dotenv from 'dotenv';

dotenv.config({ path: path.resolve(__dirname, '..', '.env') });
dotenv.config({ path: path.resolve(__dirname, '..', '..', '.env') });

import { appDb } from '../src/lib/firestore.js';
import { tenantStorage, getTenantRoot } from '../src/lib/tenant-context.js';
import { ingredientService } from '../src/services/ingredient.service.js';
import { recipeService } from '../src/services/recipe.service.js';
import { settingsService } from '../src/services/settings.service.js';
import { IngredientUnit, IngredientCategory } from '../src/constants/enums.js';

const TENANT_SLUG = 'smoovie';
const TENANT_ARG = process.argv.find((a) => a.startsWith('--tenant='))?.split('=')[1];
const DRY_RUN = !process.argv.includes('--commit');
const ENABLE_DEDUCTION = process.argv.includes('--enable-deduction');

const U = IngredientUnit;
const C = IngredientCategory;

type Line = { ing: string; qty: number };
type Row = { product: string; lines: Line[] };

// Ingredients the doc references that the ingredient seed doesn't have yet.
// Counted as whole pieces in the doc, so PCS keeps FRACTIONAL deduction sane.
const AUTO_CREATE: { name: string; unit: IngredientUnit; category: IngredientCategory }[] = [
  { name: 'Drinking straw', unit: U.PCS, category: C.DISPOSABLES },
  { name: 'Bottle', unit: U.PCS, category: C.PACKAGING },
  { name: 'Minced meat', unit: U.PCS, category: C.PROTEIN },
  { name: 'Waakye leaf', unit: U.PCS, category: C.PRODUCE },
];

// ── Line builders for the repeated drink packaging ──────────────────────────
const boba = (product: string): Row => ({
  product,
  lines: [
    { ing: 'Boba cups', qty: 1 },
    { ing: 'Boba straw', qty: 1 },
    { ing: 'Smoovie rubber', qty: 1 },
    { ing: 'Boba pearls', qty: 1 },
    { ing: 'Smoovie stickers', qty: 1 },
  ],
});
const shake = (product: string): Row => ({
  product,
  lines: [
    { ing: 'Boba cups', qty: 1 },
    { ing: 'Drinking straw', qty: 1 },
    { ing: 'Smoovie rubber', qty: 1 },
    { ing: 'Smoovie stickers', qty: 1 },
  ],
});
const juice = (product: string): Row => ({
  product,
  lines: [
    { ing: 'Bottle', qty: 1 },
    { ing: 'Smoovie rubber', qty: 1 },
    { ing: 'Smoovie stickers', qty: 1 },
  ],
});

// Ingredient names below are the CANONICAL names from seed-smoovie-ingredients.ts
// (plus the four AUTO_CREATE names) — resolved directly, no alias map needed.
const ROWS: Row[] = [
  // ── A. BOBA ───────────────────────────────────────────────────────────────
  boba('Taro-tastic Dream'),
  boba('Pinky Boo (Strawberry)'),
  boba('Dɛdɛɛdɛ (Biscoff)'),
  boba('Ahoufe Dua (Mango)'),

  // ── B. MILKSHAKES ──────────────────────────────────────────────────────────
  shake('Tumtum Broni (Oreo)'),
  shake('Ohyinani Stubborn Proud (Vanilla White Chocolate)'),
  shake('San Bra Biom (Pistachio, Vanilla)'),
  shake('Berry Akoma (Strawberry)'),

  // ── C. SMOOTHIES ───────────────────────────────────────────────────────────
  shake('Berry Interesting (Mixed Berries)'),
  shake('Sunshine Pleaser (Oats, Pineapple, Banana, Ice cream)'),
  shake('Mango Orgasm (Mango, Apple, Pineapple, Banana)'),
  shake('Coconut Blues (Blueberries, Chia seeds)'),
  shake('Bleu Paradis (Blueberry, Peach)'),

  // ── D. FRESH JUICES ────────────────────────────────────────────────────────
  juice('Watermelon'),
  juice('Pineapple'),
  juice('Sobolo'),
  juice('Yoghurt (Vanilla, Banana, Strawberry, Taro)'),

  // ── E. SIDES ───────────────────────────────────────────────────────────────
  { product: 'Spring Rolls (4 pieces)', lines: [
    { ing: 'White pack (S)', qty: 1 }, { ing: 'Smoovie rubber', qty: 1 },
    { ing: 'Spring rolls', qty: 4 }, { ing: 'Shito container', qty: 1 } ] },
  { product: 'Samosa (4 pieces)', lines: [
    { ing: 'White pack (S)', qty: 1 }, { ing: 'Smoovie rubber', qty: 1 },
    { ing: 'Samosa', qty: 4 }, { ing: 'Shito container', qty: 1 } ] },
  { product: 'Extra Chicken', lines: [
    { ing: 'White pack (S)', qty: 1 }, { ing: 'Smoovie rubber', qty: 1 }, { ing: 'Chicken', qty: 1 } ] },
  { product: 'Chicken wings only', lines: [
    { ing: 'White pack (S)', qty: 1 }, { ing: 'Smoovie rubber', qty: 1 },
    { ing: 'Chicken wings', qty: 3 }, { ing: 'Shito container', qty: 1 } ] },
  { product: 'Turkey tail only', lines: [
    { ing: 'White pack (S)', qty: 1 }, { ing: 'Smoovie rubber', qty: 1 },
    { ing: 'Turkey tail', qty: 3 }, { ing: 'Shito container', qty: 1 } ] },
  { product: 'Extra Wings', lines: [
    { ing: 'White pack (S)', qty: 1 }, { ing: 'Smoovie rubber', qty: 1 }, { ing: 'Chicken wings', qty: 1 } ] },
  { product: 'Extra Salad / Shito', lines: [ { ing: 'Shito container', qty: 1 } ] },
  { product: 'Extra Plantain/Yam/Fries', lines: [
    { ing: 'White pack (S)', qty: 1 }, { ing: 'Smoovie rubber', qty: 1 } ] },
  { product: 'Extra Sausage', lines: [
    { ing: 'White pack (S)', qty: 1 }, { ing: 'Smoovie rubber', qty: 1 }, { ing: 'Sausage', qty: 1 } ] },
  { product: 'Extra Turkey Tail', lines: [
    { ing: 'White pack (S)', qty: 1 }, { ing: 'Smoovie rubber', qty: 1 }, { ing: 'Turkey tail', qty: 1 } ] },
  { product: 'Extra Cheese', lines: [ { ing: 'Cheese', qty: 1 } ] },

  // ── F. MAIN MEALS · JOLLOF RICE ────────────────────────────────────────────
  // Tiered mains: GHS 60 → (Small), 80 → (Medium), 100 → (Large).
  { product: 'Jollof Rice with Fried or Grilled Chicken (Small)', lines: [
    { ing: 'Smoovie rubber', qty: 1 }, { ing: '60 Cedis pack', qty: 1 }, { ing: 'Jollof', qty: 1 },
    { ing: 'Chicken', qty: 1 }, { ing: 'Spoons', qty: 1 }, { ing: 'Coleslaw container', qty: 1 },
    { ing: 'Shito container', qty: 1 } ] },
  { product: 'Jollof Rice with Fried or Grilled Chicken (Medium)', lines: [
    { ing: 'Smoovie rubber', qty: 1 }, { ing: '80 Cedis pack', qty: 1 }, { ing: 'Stew bowl', qty: 1 },
    { ing: 'Jollof', qty: 1 }, { ing: 'Chicken', qty: 2 }, { ing: 'Spoons', qty: 1 },
    { ing: 'Coleslaw container', qty: 1 }, { ing: 'Shito container', qty: 1 } ] },
  { product: 'Jollof Rice with Fried or Grilled Chicken (Large)', lines: [
    { ing: 'Paper bag', qty: 1 }, { ing: '100 Cedis pack', qty: 1 }, { ing: 'Stew bowl', qty: 1 },
    { ing: 'Jollof', qty: 1 }, { ing: 'Chicken', qty: 2 }, { ing: 'Spoons', qty: 1 },
    { ing: 'Coleslaw container', qty: 1 }, { ing: 'Shito container', qty: 1 } ] },
  { product: 'Jollof Rice Spicy Honey Glazed Chicken Wings (4pcs)', lines: [
    { ing: '80 Cedis pack', qty: 1 }, { ing: 'Jollof', qty: 1 }, { ing: 'Chicken wings', qty: 3 },
    { ing: 'Spoons', qty: 1 }, { ing: 'Paper bag', qty: 1 }, { ing: 'Shito container', qty: 1 },
    { ing: 'Coleslaw container', qty: 1 }, { ing: 'Can beef', qty: 1 }, { ing: 'Chilly pepper', qty: 1 } ] },
  { product: 'Jollof Rice BBQ Turkey Wings (3pcs)', lines: [
    { ing: '80 Cedis pack', qty: 1 }, { ing: 'Jollof', qty: 1 }, { ing: 'Turkey wings', qty: 2 },
    { ing: 'Spoons', qty: 1 }, { ing: 'Paper bag', qty: 1 }, { ing: 'Shito container', qty: 1 },
    { ing: 'Coleslaw container', qty: 1 }, { ing: 'Can beef', qty: 1 }, { ing: 'Chilly pepper', qty: 1 } ] },
  { product: 'Jollof Rice with Peppered Goat (4pcs)', lines: [
    { ing: '80 Cedis pack', qty: 1 }, { ing: 'Jollof', qty: 1 }, { ing: 'Goat meat', qty: 2 },
    { ing: 'Spoons', qty: 1 }, { ing: 'Paper bag', qty: 1 }, { ing: 'Shito container', qty: 1 },
    { ing: 'Coleslaw container', qty: 1 }, { ing: 'Can beef', qty: 1 }, { ing: 'Chilly pepper', qty: 1 } ] },
  { product: 'Assorted Jollof Rice (Small)', lines: [
    { ing: '60 Cedis pack', qty: 1 }, { ing: 'Smoovie rubber', qty: 1 }, { ing: 'Jollof', qty: 1 },
    { ing: 'Chicken', qty: 1 }, { ing: 'Sausage', qty: 1 }, { ing: 'Spoons', qty: 1 },
    { ing: 'Shito container', qty: 1 } ] },
  { product: 'Assorted Jollof Rice (Medium)', lines: [
    { ing: '80 Cedis pack', qty: 1 }, { ing: 'Smoovie rubber', qty: 1 }, { ing: 'Jollof', qty: 1 },
    { ing: 'Chicken', qty: 1 }, { ing: 'Sausage', qty: 2 }, { ing: 'Spoons', qty: 1 },
    { ing: 'Shito container', qty: 1 }, { ing: 'Beef', qty: 1 } ] },
  { product: 'Assorted Jollof Rice (Large)', lines: [
    { ing: '100 Cedis pack', qty: 1 }, { ing: 'Paper bag', qty: 1 }, { ing: 'Jollof', qty: 1 },
    { ing: 'Chicken', qty: 2 }, { ing: 'Sausage', qty: 2 }, { ing: 'Spoons', qty: 1 },
    { ing: 'Shito container', qty: 1 }, { ing: 'Beef', qty: 1 } ] },
  { product: 'Jollof Rice with Beef Sauce', lines: [
    { ing: '80 Cedis pack', qty: 1 }, { ing: 'Jollof', qty: 1 }, { ing: 'Beef', qty: 1 },
    { ing: 'Spoons', qty: 1 }, { ing: 'Paper bag', qty: 1 }, { ing: 'Shito container', qty: 1 },
    { ing: 'Can beef', qty: 1 }, { ing: 'Chilly pepper', qty: 1 } ] },
  { product: 'Jollof Check Check (Small)', lines: [
    { ing: 'Graphic', qty: 1 }, { ing: 'Smoovie rubber', qty: 1 }, { ing: 'Jollof', qty: 1 },
    { ing: 'Chicken', qty: 1 }, { ing: 'Spoons', qty: 1 }, { ing: 'Eggs', qty: 2 } ] },
  { product: 'Jollof Check Check (Medium)', lines: [
    { ing: 'Graphic', qty: 1 }, { ing: 'Smoovie rubber', qty: 1 }, { ing: 'Jollof', qty: 1 },
    { ing: 'Chicken', qty: 1 }, { ing: 'Spoons', qty: 1 }, { ing: 'Eggs', qty: 2 }, { ing: 'Sausage', qty: 1 } ] },
  { product: 'Jollof Check Check (Large)', lines: [
    { ing: 'Graphic', qty: 1 }, { ing: 'Smoovie rubber', qty: 1 }, { ing: 'Jollof', qty: 1 },
    { ing: 'Chicken', qty: 2 }, { ing: 'Spoons', qty: 1 }, { ing: 'Eggs', qty: 2 }, { ing: 'Sausage', qty: 1 } ] },

  // ── F. MAIN MEALS · FRIED RICE ─────────────────────────────────────────────
  { product: 'Fried Rice with Chicken (Small)', lines: [
    { ing: 'Smoovie rubber', qty: 1 }, { ing: '60 Cedis pack', qty: 1 }, { ing: 'Fried rice', qty: 1 },
    { ing: 'Chicken', qty: 1 }, { ing: 'Spoons', qty: 1 }, { ing: 'Coleslaw container', qty: 1 },
    { ing: 'Shito container', qty: 1 } ] },
  { product: 'Fried Rice with Chicken (Medium)', lines: [
    { ing: 'Smoovie rubber', qty: 1 }, { ing: '80 Cedis pack', qty: 1 }, { ing: 'Fried rice', qty: 1 },
    { ing: 'Chicken', qty: 2 }, { ing: 'Spoons', qty: 1 }, { ing: 'Coleslaw container', qty: 1 },
    { ing: 'Shito container', qty: 1 } ] },
  { product: 'Fried Rice with Chicken (Large)', lines: [
    { ing: 'Paper bag', qty: 1 }, { ing: '100 Cedis pack', qty: 1 }, { ing: 'Fried rice', qty: 1 },
    { ing: 'Chicken', qty: 2 }, { ing: 'Spoons', qty: 1 }, { ing: 'Coleslaw container', qty: 1 },
    { ing: 'Shito container', qty: 1 } ] },
  { product: 'Fried Rice and Honey Glazed Chicken Wings (4pcs)', lines: [
    { ing: '80 Cedis pack', qty: 1 }, { ing: 'Fried rice', qty: 1 }, { ing: 'Chicken wings', qty: 3 },
    { ing: 'Spoons', qty: 1 }, { ing: 'Paper bag', qty: 1 }, { ing: 'Shito container', qty: 1 },
    { ing: 'Eggs', qty: 1 }, { ing: 'Chilly pepper', qty: 1 } ] },
  { product: 'Fried Rice and BBQ Turkey Wings (3pcs)', lines: [
    { ing: '80 Cedis pack', qty: 1 }, { ing: 'Fried rice', qty: 1 }, { ing: 'Turkey wings', qty: 2 },
    { ing: 'Spoons', qty: 1 }, { ing: 'Paper bag', qty: 1 }, { ing: 'Shito container', qty: 1 },
    { ing: 'Eggs', qty: 1 }, { ing: 'Chilly pepper', qty: 1 } ] },
  { product: 'Fried Rice with Peppered Goat (4pcs)', lines: [
    { ing: '80 Cedis pack', qty: 1 }, { ing: 'Fried rice', qty: 1 }, { ing: 'Goat meat', qty: 2 },
    { ing: 'Spoons', qty: 1 }, { ing: 'Paper bag', qty: 1 }, { ing: 'Shito container', qty: 1 },
    { ing: 'Eggs', qty: 1 }, { ing: 'Chilly pepper', qty: 1 } ] },
  { product: 'Assorted Fried Rice (Small)', lines: [
    { ing: '60 Cedis pack', qty: 1 }, { ing: 'Smoovie rubber', qty: 1 }, { ing: 'Fried rice', qty: 1 },
    { ing: 'Chicken', qty: 1 }, { ing: 'Sausage', qty: 1 }, { ing: 'Spoons', qty: 1 },
    { ing: 'Shito container', qty: 1 } ] },
  { product: 'Assorted Fried Rice (Medium)', lines: [
    { ing: '80 Cedis pack', qty: 1 }, { ing: 'Smoovie rubber', qty: 1 }, { ing: 'Fried rice', qty: 1 },
    { ing: 'Chicken', qty: 1 }, { ing: 'Sausage', qty: 2 }, { ing: 'Spoons', qty: 1 },
    { ing: 'Shito container', qty: 1 }, { ing: 'Beef', qty: 1 } ] },
  { product: 'Assorted Fried Rice (Large)', lines: [
    { ing: '100 Cedis pack', qty: 1 }, { ing: 'Paper bag', qty: 1 }, { ing: 'Fried rice', qty: 1 },
    { ing: 'Chicken', qty: 2 }, { ing: 'Sausage', qty: 2 }, { ing: 'Spoons', qty: 1 },
    { ing: 'Shito container', qty: 1 }, { ing: 'Beef', qty: 1 } ] },
  { product: 'Fried Rice with Beef Sauce', lines: [
    { ing: '80 Cedis pack', qty: 1 }, { ing: 'Fried rice', qty: 1 }, { ing: 'Beef', qty: 1 },
    { ing: 'Spoons', qty: 1 }, { ing: 'Paper bag', qty: 1 }, { ing: 'Shito container', qty: 1 },
    { ing: 'Eggs', qty: 1 }, { ing: 'Chilly pepper', qty: 1 } ] },
  { product: 'Check Check (Small)', lines: [
    { ing: 'Graphic', qty: 1 }, { ing: 'Smoovie rubber', qty: 1 }, { ing: 'Fried rice', qty: 1 },
    { ing: 'Chicken', qty: 1 }, { ing: 'Spoons', qty: 1 }, { ing: 'Eggs', qty: 2 } ] },
  { product: 'Check Check (Medium)', lines: [
    { ing: 'Graphic', qty: 1 }, { ing: 'Smoovie rubber', qty: 1 }, { ing: 'Fried rice', qty: 1 },
    { ing: 'Chicken', qty: 1 }, { ing: 'Spoons', qty: 1 }, { ing: 'Eggs', qty: 2 }, { ing: 'Sausage', qty: 1 } ] },
  { product: 'Check Check (Large)', lines: [
    { ing: 'Graphic', qty: 1 }, { ing: 'Smoovie rubber', qty: 1 }, { ing: 'Fried rice', qty: 1 },
    { ing: 'Chicken', qty: 2 }, { ing: 'Spoons', qty: 1 }, { ing: 'Eggs', qty: 2 }, { ing: 'Sausage', qty: 1 } ] },

  // ── F. MAIN MEALS · CHIPS & FRIES (doc "Others") ───────────────────────────
  { product: 'French Fries with Chicken', lines: [
    { ing: '80 Cedis pack', qty: 1 }, { ing: 'Fries (100)', qty: 1 }, { ing: 'Chicken', qty: 2 },
    { ing: 'Smoovie rubber', qty: 1 } ] },
  { product: 'Yam Chips with Smoovie Special T.', lines: [
    { ing: '80 Cedis pack', qty: 1 }, { ing: 'Yam', qty: 1 }, { ing: 'Turkey tail', qty: 3 },
    { ing: 'Smoovie rubber', qty: 1 } ] },
  { product: 'Yam Chips with BBQ Wings (4pcs)', lines: [
    { ing: '80 Cedis pack', qty: 1 }, { ing: 'Yam', qty: 1 }, { ing: 'Chicken wings', qty: 3 },
    { ing: 'Smoovie rubber', qty: 1 } ] },
  { product: 'Yam Chips with Turkey Wings (3pcs)', lines: [
    { ing: '80 Cedis pack', qty: 1 }, { ing: 'Yam', qty: 1 }, { ing: 'Turkey wings', qty: 2 },
    { ing: 'Smoovie rubber', qty: 1 } ] },

  // ── F. MAIN MEALS · NOODLES & PASTA ────────────────────────────────────────
  { product: 'Assorted Noodles (Small)', lines: [
    { ing: '100 Cedis pack', qty: 1 }, { ing: 'Fork', qty: 1 }, { ing: 'Paper bag', qty: 1 },
    { ing: 'Chicken', qty: 1 }, { ing: 'Sausage', qty: 1 }, { ing: 'Eggs', qty: 1 }, { ing: 'Noodles', qty: 1 } ] },
  { product: 'Assorted Noodles (Medium)', lines: [
    { ing: '100 Cedis pack', qty: 1 }, { ing: 'Fork', qty: 1 }, { ing: 'Paper bag', qty: 1 },
    { ing: 'Beef', qty: 1 }, { ing: 'Chicken', qty: 1 }, { ing: 'Sausage', qty: 2 }, { ing: 'Eggs', qty: 1 },
    { ing: 'Noodles', qty: 1 } ] },
  { product: 'Assorted Noodles (Large)', lines: [
    { ing: '100 Cedis pack', qty: 1 }, { ing: 'Fork', qty: 1 }, { ing: 'Paper bag', qty: 1 },
    { ing: 'Beef', qty: 1 }, { ing: 'Chicken', qty: 2 }, { ing: 'Sausage', qty: 2 }, { ing: 'Eggs', qty: 1 },
    { ing: 'Noodles', qty: 1 } ] },
  { product: 'Seafood Noodles', lines: [
    { ing: '100 Cedis pack', qty: 1 }, { ing: 'Beef', qty: 1 }, { ing: 'Fork', qty: 1 },
    { ing: 'Sausage', qty: 2 }, { ing: 'Noodles', qty: 1 } ] },
  { product: 'Assorted Spaghetti (Small)', lines: [
    { ing: '100 Cedis pack', qty: 1 }, { ing: 'Fork', qty: 1 }, { ing: 'Paper bag', qty: 1 },
    { ing: 'Beef', qty: 1 }, { ing: 'Chicken', qty: 1 }, { ing: 'Sausage', qty: 2 }, { ing: 'Eggs', qty: 1 },
    { ing: 'Spaghetti', qty: 1 } ] },
  { product: 'Assorted Spaghetti (Medium)', lines: [
    { ing: '100 Cedis pack', qty: 1 }, { ing: 'Fork', qty: 1 }, { ing: 'Paper bag', qty: 1 },
    { ing: 'Beef', qty: 1 }, { ing: 'Chicken', qty: 1 }, { ing: 'Sausage', qty: 2 }, { ing: 'Eggs', qty: 1 },
    { ing: 'Spaghetti', qty: 1 } ] },
  { product: 'Assorted Spaghetti (Large)', lines: [
    { ing: '100 Cedis pack', qty: 1 }, { ing: 'Fork', qty: 1 }, { ing: 'Paper bag', qty: 1 },
    { ing: 'Beef', qty: 1 }, { ing: 'Chicken', qty: 2 }, { ing: 'Sausage', qty: 2 }, { ing: 'Eggs', qty: 1 },
    { ing: 'Spaghetti', qty: 1 } ] },

  // ── F. MAIN MEALS · SPECIALS ───────────────────────────────────────────────
  // Product merges beef & chicken variants; seed the chicken shawarma BOM.
  { product: 'Beef/Chicken Shawarma', lines: [
    { ing: 'Chicken', qty: 2 }, { ing: 'Minced meat', qty: 1 }, { ing: 'Smoovie paper', qty: 1 },
    { ing: 'Smoovie rubber', qty: 1 }, { ing: 'Shawarma wraps', qty: 1 } ] },
  { product: 'Beef/Chicken Burger', lines: [
    { ing: 'Smoovie paper', qty: 1 }, { ing: 'Smoovie rubber', qty: 1 }, { ing: 'Burger bread', qty: 1 },
    { ing: 'Burger meat (beef)', qty: 1 } ] },
  { product: 'Mixed Shawarma', lines: [
    { ing: 'Sausage', qty: 2 }, { ing: 'Beef', qty: 2 }, { ing: 'Minced meat', qty: 1 },
    { ing: 'Chicken', qty: 1 }, { ing: 'Smoovie paper', qty: 1 }, { ing: 'Smoovie rubber', qty: 1 },
    { ing: 'Shawarma wraps', qty: 1 } ] },
  { product: 'Loaded Fries (Medium)', lines: [
    { ing: '60 Cedis pack', qty: 1 }, { ing: 'Sausage', qty: 1 }, { ing: 'Chicken', qty: 2 },
    { ing: 'Paper bag', qty: 1 }, { ing: 'Fork', qty: 1 }, { ing: 'Fries (100)', qty: 1 },
    { ing: 'Minced meat', qty: 1 } ] },
  { product: 'Loaded Fries (Large)', lines: [
    { ing: '60 Cedis pack', qty: 1 }, { ing: 'Sausage', qty: 2 }, { ing: 'Chicken', qty: 2 },
    { ing: 'Paper bag', qty: 1 }, { ing: 'Minced meat', qty: 1 }, { ing: 'Fork', qty: 1 },
    { ing: 'Fries (120)', qty: 1 } ] },

  // ── F. MAIN MEALS · PIZZA (doc gives one BOM; applied to Medium & Large) ────
  ...['All Season', 'Meatlovers', 'Beef Tuna Margherita', 'BBQ Lovers', 'Smoovie Special Quesadillas']
    .flatMap((base) => {
      const byBase: Record<string, Line[]> = {
        'All Season': [
          { ing: 'Pizza box (M)', qty: 1 }, { ing: 'Beef', qty: 1 }, { ing: 'Chicken', qty: 2 },
          { ing: 'Sausage', qty: 2 }, { ing: 'Minced meat', qty: 1 }, { ing: 'Smoovie stickers', qty: 1 } ],
        'Meatlovers': [
          { ing: 'Pizza box (M)', qty: 1 }, { ing: 'Beef', qty: 2 }, { ing: 'Chicken', qty: 1 },
          { ing: 'Sausage', qty: 2 }, { ing: 'Minced meat', qty: 1 }, { ing: 'Smoovie stickers', qty: 1 } ],
        'Beef Tuna Margherita': [
          { ing: 'Pizza box (M)', qty: 1 }, { ing: 'Beef', qty: 2 }, { ing: 'Minced meat', qty: 1 },
          { ing: 'Smoovie stickers', qty: 1 } ],
        'BBQ Lovers': [
          { ing: 'Pizza box (M)', qty: 1 }, { ing: 'Chicken', qty: 2 }, { ing: 'Sausage', qty: 2 },
          { ing: 'Minced meat', qty: 1 }, { ing: 'Smoovie stickers', qty: 1 } ],
        'Smoovie Special Quesadillas': [
          { ing: 'Pizza box (M)', qty: 1 }, { ing: 'Minced meat', qty: 1 }, { ing: 'Smoovie stickers', qty: 1 } ],
      };
      return [
        { product: `${base} (Medium)`, lines: byBase[base] },
        { product: `${base} (Large)`, lines: byBase[base] },
      ];
    }),

  // ── G. DAILY MENU (privateOnly dishes; some names repeat across days) ───────
  { product: 'Banku with Okro Stew', lines: [
    { ing: 'Paper bag', qty: 1 }, { ing: 'White pack (S)', qty: 1 }, { ing: 'Stew bowl', qty: 1 } ] },
  { product: 'Fufu and Light Soup', lines: [
    { ing: 'Paper bag', qty: 1 }, { ing: 'White pack (S)', qty: 1 }, { ing: 'Stew bowl', qty: 1 } ] },
  { product: 'Konkonte and Groundnut Soup', lines: [
    { ing: 'Paper bag', qty: 1 }, { ing: 'White pack (S)', qty: 1 }, { ing: 'Stew bowl', qty: 1 },
    { ing: 'Chicken', qty: 1 } ] },
  { product: 'Emotuo and Palm Nut Soup', lines: [
    { ing: 'Paper bag', qty: 1 }, { ing: 'White pack (S)', qty: 1 }, { ing: 'Stew bowl', qty: 1 } ] },
  { product: 'Mpotompoto', lines: [
    { ing: 'Paper bag', qty: 1 }, { ing: '60 Cedis pack', qty: 1 } ] },
  { product: 'Plain Rice and Chicken Stew', lines: [
    { ing: 'Paper bag', qty: 1 }, { ing: 'White pack (S)', qty: 1 }, { ing: 'Stew bowl', qty: 1 },
    { ing: 'Chicken', qty: 2 }, { ing: 'Coleslaw container', qty: 1 }, { ing: 'Shito container', qty: 1 },
    { ing: 'Spoons', qty: 1 } ] },
  { product: 'Fried Rice and Honey-Glazed Chicken Wings', lines: [
    { ing: 'Paper bag', qty: 1 }, { ing: 'White pack (S)', qty: 1 }, { ing: 'Stew bowl', qty: 1 },
    { ing: 'Fried rice', qty: 1 }, { ing: 'Chicken wings', qty: 4 }, { ing: 'Spoons', qty: 1 },
    { ing: 'Shito container', qty: 1 }, { ing: 'Coleslaw container', qty: 1 } ] },
  { product: 'Boiled Yam and Egg Stew', lines: [
    { ing: 'Paper bag', qty: 1 }, { ing: 'White pack (S)', qty: 1 }, { ing: 'Stew bowl', qty: 1 } ] },
  { product: 'Banku and Grilled Tilapia', lines: [
    { ing: 'Paper bag', qty: 1 }, { ing: 'White pack (S)', qty: 1 }, { ing: 'Stew bowl', qty: 1 },
    { ing: 'Tilapia', qty: 1 } ] },
  { product: 'Jollof Rice and Grilled Chicken', lines: [
    { ing: 'Paper bag', qty: 1 }, { ing: 'White pack (S)', qty: 1 }, { ing: 'Stew bowl', qty: 1 },
    { ing: 'Jollof', qty: 1 }, { ing: 'Chicken', qty: 2 }, { ing: 'Spoons', qty: 1 },
    { ing: 'Coleslaw container', qty: 1 }, { ing: 'Shito container', qty: 1 } ] },
  // Waakye appears Tue (no egg) and Sat (with egg); seed the superset on both.
  { product: 'Waakye', lines: [
    { ing: 'Paper bag', qty: 1 }, { ing: 'Waakye leaf', qty: 2 }, { ing: 'Chicken', qty: 1 },
    { ing: 'Sausage', qty: 1 }, { ing: 'Eggs', qty: 1 } ] },
  { product: 'Plain Rice and Goat Meat Stew', lines: [
    { ing: 'Paper bag', qty: 1 }, { ing: 'White pack (S)', qty: 1 }, { ing: 'Stew bowl', qty: 1 },
    { ing: 'Plain rice', qty: 1 }, { ing: 'Chicken wings', qty: 4 }, { ing: 'Spoons', qty: 1 } ] },
  { product: 'Fried Plantain and Beans Stew', lines: [
    { ing: 'Paper bag', qty: 1 }, { ing: 'White pack (S)', qty: 1 }, { ing: 'Stew bowl', qty: 1 },
    { ing: 'Eggs', qty: 1 } ] },
  { product: 'Plain Rice and Chicken Sauce', lines: [
    { ing: 'Paper bag', qty: 1 }, { ing: 'White pack (S)', qty: 1 }, { ing: 'Stew bowl', qty: 1 },
    { ing: 'Plain rice', qty: 1 }, { ing: 'Chicken', qty: 2 }, { ing: 'Spoons', qty: 1 },
    { ing: 'Shito container', qty: 1 }, { ing: 'Coleslaw container', qty: 1 } ] },
  { product: 'TZ and Ayoyo', lines: [
    { ing: 'Paper bag', qty: 1 }, { ing: 'White pack (S)', qty: 1 }, { ing: 'Stew bowl', qty: 1 } ] },
  { product: 'Fried Rice and Beef Sauce', lines: [
    { ing: 'Paper bag', qty: 1 }, { ing: '60 Cedis pack', qty: 1 }, { ing: 'Fried rice', qty: 1 },
    { ing: 'Beef', qty: 1 }, { ing: 'Spoons', qty: 1 }, { ing: 'Shito container', qty: 1 } ] },
  { product: 'Fufu and Palm Nut Soup', lines: [
    { ing: 'Paper bag', qty: 1 }, { ing: 'White pack (S)', qty: 1 }, { ing: 'Stew bowl', qty: 1 } ] },
  { product: 'Omotuo and Groundnut Soup', lines: [
    { ing: 'Paper bag', qty: 1 }, { ing: 'White pack (S)', qty: 1 }, { ing: 'Stew bowl', qty: 1 },
    { ing: 'Chicken', qty: 1 } ] },
  { product: 'Assorted Spaghetti', lines: [
    { ing: 'Paper bag', qty: 1 }, { ing: '60 Cedis pack', qty: 1 }, { ing: 'Spaghetti', qty: 1 },
    { ing: 'Beef', qty: 1 }, { ing: 'Chicken', qty: 2 }, { ing: 'Sausage', qty: 2 },
    { ing: 'Shito container', qty: 1 } ] },
  { product: 'Banku and Okro', lines: [
    { ing: 'Paper bag', qty: 1 }, { ing: 'White pack (S)', qty: 1 }, { ing: 'Stew bowl', qty: 1 } ] },
  { product: 'Ampesi and Kontomire Abom', lines: [
    { ing: 'Paper bag', qty: 1 }, { ing: 'White pack (S)', qty: 1 }, { ing: 'Stew bowl', qty: 1 } ] },
  { product: 'Cocoyam and Garden Eggs Abom', lines: [
    { ing: 'Paper bag', qty: 1 }, { ing: 'White pack (S)', qty: 1 }, { ing: 'Stew bowl', qty: 1 } ] },
  { product: 'Fried Rice with BBQ Wings and Turkey Tail', lines: [
    { ing: 'Paper bag', qty: 1 }, { ing: 'White pack (S)', qty: 1 }, { ing: 'Stew bowl', qty: 1 },
    { ing: 'Fried rice', qty: 1 }, { ing: 'Chicken wings', qty: 4 }, { ing: 'Spoons', qty: 1 },
    { ing: 'Shito container', qty: 1 }, { ing: 'Coleslaw container', qty: 1 } ] },
  { product: 'Zongo Rice', lines: [
    { ing: 'Paper bag', qty: 1 }, { ing: 'White pack (S)', qty: 1 }, { ing: 'Stew bowl', qty: 1 },
    { ing: 'Plain rice', qty: 1 }, { ing: 'Waakye leaf', qty: 1 }, { ing: 'Eggs', qty: 1 },
    { ing: 'Spoons', qty: 1 } ] },
  { product: 'Plain Rice and Palava Sauce', lines: [
    { ing: 'Paper bag', qty: 1 }, { ing: 'White pack (S)', qty: 1 }, { ing: 'Stew bowl', qty: 1 },
    { ing: 'Plain rice', qty: 1 }, { ing: 'Chicken', qty: 1 }, { ing: 'Spoons', qty: 1 } ] },
  { product: 'Fante Kenkey with Turkey Tail', lines: [
    { ing: 'Paper bag', qty: 1 }, { ing: 'White pack (S)', qty: 2 }, { ing: 'Coleslaw container', qty: 1 },
    { ing: 'Shito container', qty: 1 } ] },
  { product: 'Fufu and Green Soup', lines: [
    { ing: 'Paper bag', qty: 1 }, { ing: 'White pack (S)', qty: 1 }, { ing: 'Stew bowl', qty: 1 } ] },
  { product: 'Boiled Yam and Palava Sauce', lines: [
    { ing: 'Paper bag', qty: 1 }, { ing: 'White pack (S)', qty: 1 }, { ing: 'Stew bowl', qty: 1 } ] },
  { product: 'Ga Kenkey', lines: [
    { ing: 'Paper bag', qty: 1 }, { ing: 'White pack (S)', qty: 2 }, { ing: 'Shito container', qty: 2 },
    { ing: 'Eggs', qty: 1 } ] },
  { product: 'Fufu and Tilapia Light Soup', lines: [
    { ing: 'Paper bag', qty: 1 }, { ing: 'White pack (S)', qty: 1 }, { ing: 'Stew bowl', qty: 1 },
    { ing: 'Tilapia', qty: 1 }, { ing: 'Spoons', qty: 1 } ] },
  { product: 'Fried Rice and Grilled Chicken', lines: [
    { ing: 'Paper bag', qty: 1 }, { ing: '60 Cedis pack', qty: 1 }, { ing: 'Shito container', qty: 1 },
    { ing: 'Coleslaw container', qty: 1 }, { ing: 'Fried rice', qty: 1 }, { ing: 'Chicken', qty: 2 },
    { ing: 'Spoons', qty: 1 } ] },
];

type IngRef = { id: string; name: string; unit: IngredientUnit };

async function main() {
  const db = appDb();
  let tenantId = TENANT_ARG;
  if (!tenantId) {
    const snap = await db.collection('tenants').where('slug', '==', TENANT_SLUG).limit(1).get();
    if (snap.empty) {
      console.error(`Tenant with slug "${TENANT_SLUG}" not found. Provision it first.`);
      process.exit(1);
    }
    tenantId = snap.docs[0].id;
  }

  console.log(
    `Seeding ${ROWS.length} recipes for tenant ${tenantId} (${TENANT_SLUG})` +
      (DRY_RUN ? '  [DRY RUN — no writes]' : ''),
  );

  await tenantStorage.run(
    { tenantId, tenantSlug: TENANT_SLUG } as Parameters<typeof tenantStorage.run>[0],
    async () => {
      // ── Resolve ingredients (auto-create the four missing), keyed by lc name.
      const existingIng = await ingredientService.list({ limit: 1000 });
      const ingByName = new Map<string, IngRef>(
        existingIng.data.map((i: any) => [i.name.trim().toLowerCase(), { id: i.id, name: i.name, unit: i.unit }]),
      );

      let ingCreated = 0;
      for (const spec of AUTO_CREATE) {
        const key = spec.name.toLowerCase();
        if (ingByName.has(key)) continue;
        if (!DRY_RUN) {
          const created = await ingredientService.create({
            name: spec.name,
            unit: spec.unit,
            costPerUnit: 0,
            category: spec.category,
          });
          ingByName.set(key, { id: created.id, name: created.name, unit: created.unit });
        } else {
          ingByName.set(key, { id: `<dry:${key}>`, name: spec.name, unit: spec.unit });
        }
        console.log(`  + ingredient  ${spec.name}  [${spec.category}] ${spec.unit}  (auto-created)`);
        ingCreated++;
      }

      // ── Index live products by lowercased name → [ids] (names can repeat).
      const prodSnap = await getTenantRoot().collection('products').get();
      const productsByName = new Map<string, { id: string; name: string }[]>();
      for (const d of prodSnap.docs) {
        const data = d.data() as { name: string; nameLower?: string };
        const key = (data.nameLower ?? data.name ?? '').trim().toLowerCase();
        if (!key) continue;
        const arr = productsByName.get(key) ?? [];
        arr.push({ id: d.id, name: data.name });
        productsByName.set(key, arr);
      }

      // ── Existing recipes, indexed for idempotent upsert.
      const recSnap = await getTenantRoot().collection('recipes').get();
      const recipeByProduct = new Map<string, string>();
      const recipeByNameLower = new Map<string, string>();
      for (const d of recSnap.docs) {
        const data = d.data() as { productId?: string | null; nameLower?: string };
        if (data.productId) recipeByProduct.set(data.productId, d.id);
        if (data.nameLower) recipeByNameLower.set(data.nameLower, d.id);
      }

      let created = 0;
      let updated = 0;
      let orphanCreated = 0;
      let orphanUpdated = 0;
      let linesTotal = 0;
      const skippedLines: string[] = [];
      const unmatchedProducts: string[] = [];
      const unitMismatches: string[] = [];

      for (const row of ROWS) {
        // Build the resolved ingredient input for this row.
        const input: { ingredientId: string; quantity: number; unit: IngredientUnit }[] = [];
        for (const line of row.lines) {
          const ref = ingByName.get(line.ing.toLowerCase());
          if (!ref) {
            skippedLines.push(`${row.product}  →  ${line.ing} (x${line.qty})`);
            continue;
          }
          input.push({ ingredientId: ref.id, quantity: line.qty, unit: ref.unit });
          linesTotal++;
          // Flag piece-counts against weight/crate-stocked ingredients.
          if (ref.unit !== U.PCS) {
            unitMismatches.push(`${row.product}  →  ${ref.name} (${ref.unit}) x${line.qty}`);
          }
        }
        if (input.length === 0) {
          console.log(`  ! ${row.product}: no resolvable ingredient lines — skipped`);
          continue;
        }

        const matches = productsByName.get(row.product.toLowerCase()) ?? [];

        if (matches.length === 0) {
          // Orphan: name-only recipe.
          unmatchedProducts.push(row.product);
          const existingId = recipeByNameLower.get(row.product.toLowerCase());
          if (DRY_RUN) {
            console.log(`  ${existingId ? '~' : '+'} [orphan] ${row.product}  (${input.length} lines)`);
            existingId ? orphanUpdated++ : orphanCreated++;
            continue;
          }
          if (existingId) {
            await recipeService.update(existingId, { ingredients: input });
            orphanUpdated++;
          } else {
            const rec = await recipeService.create({ name: row.product, ingredients: input });
            recipeByNameLower.set(row.product.toLowerCase(), rec.id);
            orphanCreated++;
          }
          console.log(`  ${existingId ? '~' : '+'} [orphan] ${row.product}  (${input.length} lines)`);
          continue;
        }

        // One recipe per matching product (daily-menu names repeat across days).
        for (const prod of matches) {
          const existingId = recipeByProduct.get(prod.id);
          if (DRY_RUN) {
            console.log(`  ${existingId ? '~' : '+'} ${prod.name}  (${input.length} lines)`);
            existingId ? updated++ : created++;
            continue;
          }
          if (existingId) {
            await recipeService.update(existingId, { ingredients: input });
            updated++;
          } else {
            const rec = await recipeService.create({ productId: prod.id, ingredients: input });
            recipeByProduct.set(prod.id, rec.id);
            created++;
          }
          console.log(`  ${existingId ? '~' : '+'} ${prod.name}  (${input.length} lines)`);
        }
      }

      // ── Optional: enable FRACTIONAL deduction (separate, explicit step).
      if (ENABLE_DEDUCTION) {
        if (DRY_RUN) {
          console.log('\n  [dry-run] would set settings/store.ingredientDeductionMode = FRACTIONAL');
        } else {
          await settingsService.update({ ingredientDeductionMode: 'FRACTIONAL' });
          console.log('\n  ⚙️  ingredientDeductionMode → FRACTIONAL (sales now decrement ingredient stock)');
        }
      }

      // ── Report.
      console.log(
        `\nDone. recipes: created=${created} updated=${updated} | ` +
          `orphans: created=${orphanCreated} updated=${orphanUpdated} | ` +
          `ingredients auto-created=${ingCreated} | lines=${linesTotal}` +
          (DRY_RUN ? '  (dry run — nothing written)' : ''),
      );

      if (unmatchedProducts.length) {
        console.log(`\n⚠️  ${unmatchedProducts.length} doc entries had NO matching product (seeded as orphan recipes):`);
        for (const p of unmatchedProducts) console.log(`     • ${p}`);
      }
      if (skippedLines.length) {
        console.log(`\n⚠️  ${skippedLines.length} lines skipped (unresolved ingredient — fix the name in ROWS):`);
        for (const l of skippedLines) console.log(`     • ${l}`);
      }
      if (unitMismatches.length) {
        console.log(
          `\n⚠️  ${unitMismatches.length} lines count PIECES of a non-PCS ingredient. FRACTIONAL deduction ` +
            `subtracts the raw quantity with NO unit conversion, so review these before --enable-deduction:`,
        );
        for (const m of unitMismatches) console.log(`     • ${m}`);
      }
    },
  );

  process.exit(0);
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
