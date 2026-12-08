/**
 * Pins the item-scoped coupon discount base (money path): a product/category
 * scoped coupon must discount only the eligible cart lines, never the whole cart.
 *
 * Pure — no emulator needed:  npx tsx scripts/test-coupon-item-scope.ts
 */
import { eligibleItemsBase } from '../src/services/coupon.service.js';

let failures = 0;
function check(name: string, actual: number, expected: number) {
  const ok = Math.abs(actual - expected) < 1e-9;
  console.log(`${ok ? '✅' : '❌'} ${name} — got ${actual}, expected ${expected}`);
  if (!ok) failures++;
}

const none = {
  eligibleProductIds: [] as string[],
  eligibleCategoryIds: [] as string[],
  excludedProductIds: [] as string[],
  excludedCategoryIds: [] as string[],
};

const cart = [
  { productId: 'pizza', categoryId: 'food', lineTotal: 50 },
  { productId: 'coke', categoryId: 'drinks', lineTotal: 30 },
  { productId: 'water', categoryId: 'drinks', lineTotal: 20 },
];

// Eligible by product → only that line.
check('product-eligible', eligibleItemsBase({ ...none, eligibleProductIds: ['pizza'] }, cart), 50);

// Eligible by category → every line in it.
check('category-eligible', eligibleItemsBase({ ...none, eligibleCategoryIds: ['drinks'] }, cart), 50);

// Eligible product OR category → union of both.
check('eligible-union',
  eligibleItemsBase({ ...none, eligibleProductIds: ['pizza'], eligibleCategoryIds: ['drinks'] }, cart), 100);

// No eligible list, excluded product → whole cart minus it.
check('excluded-product', eligibleItemsBase({ ...none, excludedProductIds: ['water'] }, cart), 80);

// No eligible list, excluded category → whole cart minus that category.
check('excluded-category', eligibleItemsBase({ ...none, excludedCategoryIds: ['drinks'] }, cart), 50);

// Eligible category minus an excluded product inside it.
check('eligible-minus-excluded',
  eligibleItemsBase({ ...none, eligibleCategoryIds: ['drinks'], excludedProductIds: ['water'] }, cart), 30);

// Eligible list set but nothing matches → base 0 (coupon discounts nothing).
check('no-eligible-match', eligibleItemsBase({ ...none, eligibleProductIds: ['burger'] }, cart), 0);

// Null category ids are tolerated (product-only match still works).
check('null-category',
  eligibleItemsBase({ ...none, eligibleProductIds: ['pizza'] }, [
    { productId: 'pizza', categoryId: null, lineTotal: 50 },
    { productId: 'coke', categoryId: null, lineTotal: 30 },
  ]), 50);

if (failures > 0) {
  console.error(`\n${failures} check(s) failed`);
  process.exit(1);
}
console.log('\nAll coupon item-scope checks passed.');
