/**
 * Default restaurant chart of accounts (Finance PRD F2) and the default
 * mappings the auto-poster uses. Seeded once, on setup, by
 * `ledgerService.setup()`; after that the chart belongs to the tenant (it can
 * rename, add and deactivate accounts — an account with postings can never be
 * deleted, only deactivated).
 *
 * `systemKey` marks the accounts the auto-poster needs to find by ROLE rather
 * than by code ("the till cash account", "cash over/short"). Codes are just the
 * defaults: a tenant can point a mapping at any account in Settings.
 */

export type AccountType = 'ASSET' | 'LIABILITY' | 'EQUITY' | 'REVENUE' | 'EXPENSE';

export interface DefaultAccount {
  code: string;
  name: string;
  type: AccountType;
  group: string;
  /** Contra accounts carry the opposite normal balance to their type. */
  isContra?: boolean;
  systemKey?: SystemAccountKey;
}

export type SystemAccountKey =
  | 'CASH_ON_HAND'
  | 'BANK'
  | 'MOMO_CLEARING'
  | 'MOMO_WALLET'
  | 'CARD_CLEARING'
  | 'ONLINE_CLEARING'
  | 'RECEIVABLES'
  | 'PAYABLES'
  | 'TAX_OUTPUT'
  | 'STORE_CREDIT'
  | 'RETAINED_EARNINGS'
  | 'OPENING_BALANCE'
  | 'REVENUE_FOOD'
  | 'DELIVERY_INCOME'
  | 'CATERING_INCOME'
  | 'DISCOUNTS'
  | 'OTHER_INCOME'
  | 'CASH_OVER_SHORT'
  | 'MISC_EXPENSE'
  | 'ROUNDING'
  | 'SUSPENSE';

export const DEFAULT_CHART: DefaultAccount[] = [
  // ── Assets ────────────────────────────────────────────────────────────────
  { code: '1000', name: 'Cash on hand (till)', type: 'ASSET', group: 'Cash and bank', systemKey: 'CASH_ON_HAND' },
  { code: '1010', name: 'Petty cash', type: 'ASSET', group: 'Cash and bank' },
  { code: '1020', name: 'Bank account', type: 'ASSET', group: 'Cash and bank', systemKey: 'BANK' },
  { code: '1100', name: 'Mobile money clearing (sales)', type: 'ASSET', group: 'Cash and bank', systemKey: 'MOMO_CLEARING' },
  { code: '1110', name: 'MTN MoMo wallet', type: 'ASSET', group: 'Cash and bank', systemKey: 'MOMO_WALLET' },
  { code: '1111', name: 'Telecel Cash wallet', type: 'ASSET', group: 'Cash and bank' },
  { code: '1112', name: 'AirtelTigo Money wallet', type: 'ASSET', group: 'Cash and bank' },
  { code: '1120', name: 'Card clearing', type: 'ASSET', group: 'Cash and bank', systemKey: 'CARD_CLEARING' },
  { code: '1130', name: 'Online payments clearing (Paystack)', type: 'ASSET', group: 'Cash and bank', systemKey: 'ONLINE_CLEARING' },
  { code: '1140', name: 'Cash in transit', type: 'ASSET', group: 'Cash and bank' },
  { code: '1200', name: 'Trade receivables (house accounts)', type: 'ASSET', group: 'Receivables', systemKey: 'RECEIVABLES' },
  { code: '1210', name: 'Staff advances', type: 'ASSET', group: 'Receivables' },
  { code: '1220', name: 'Other receivables', type: 'ASSET', group: 'Receivables' },
  { code: '1300', name: 'Inventory: food', type: 'ASSET', group: 'Inventory' },
  { code: '1310', name: 'Inventory: beverages', type: 'ASSET', group: 'Inventory' },
  { code: '1320', name: 'Inventory: packaging', type: 'ASSET', group: 'Inventory' },
  { code: '1400', name: 'Prepayments', type: 'ASSET', group: 'Other current assets' },
  { code: '1410', name: 'VAT input (recoverable)', type: 'ASSET', group: 'Other current assets' },
  { code: '1500', name: 'Kitchen equipment', type: 'ASSET', group: 'Property and equipment' },
  { code: '1510', name: 'Furniture and fittings', type: 'ASSET', group: 'Property and equipment' },
  { code: '1520', name: 'Vehicles and delivery bikes', type: 'ASSET', group: 'Property and equipment' },
  { code: '1530', name: 'Computers and POS hardware', type: 'ASSET', group: 'Property and equipment' },
  { code: '1590', name: 'Accumulated depreciation', type: 'ASSET', group: 'Property and equipment', isContra: true },

  // ── Liabilities ───────────────────────────────────────────────────────────
  { code: '2000', name: 'Trade payables (suppliers)', type: 'LIABILITY', group: 'Payables', systemKey: 'PAYABLES' },
  { code: '2010', name: 'Accrued expenses', type: 'LIABILITY', group: 'Payables' },
  { code: '2100', name: 'Output VAT and levies', type: 'LIABILITY', group: 'Taxes', systemKey: 'TAX_OUTPUT' },
  { code: '2110', name: 'NHIL payable', type: 'LIABILITY', group: 'Taxes' },
  { code: '2120', name: 'GETFund levy payable', type: 'LIABILITY', group: 'Taxes' },
  { code: '2130', name: 'COVID-19 levy payable', type: 'LIABILITY', group: 'Taxes' },
  { code: '2140', name: 'Tourism levy payable', type: 'LIABILITY', group: 'Taxes' },
  { code: '2200', name: 'PAYE payable', type: 'LIABILITY', group: 'Staff liabilities' },
  { code: '2210', name: 'SSNIT payable', type: 'LIABILITY', group: 'Staff liabilities' },
  { code: '2220', name: 'Withholding tax payable', type: 'LIABILITY', group: 'Taxes' },
  { code: '2230', name: 'Net wages payable', type: 'LIABILITY', group: 'Staff liabilities' },
  { code: '2300', name: 'Tips and service charge payable', type: 'LIABILITY', group: 'Staff liabilities' },
  { code: '2310', name: 'Customer store credit', type: 'LIABILITY', group: 'Customer liabilities', systemKey: 'STORE_CREDIT' },
  { code: '2320', name: 'Customer deposits (pre-orders, catering)', type: 'LIABILITY', group: 'Customer liabilities' },
  { code: '2400', name: 'Loans and borrowings', type: 'LIABILITY', group: 'Borrowings' },
  { code: '2900', name: 'Suspense', type: 'LIABILITY', group: 'Other liabilities', systemKey: 'SUSPENSE' },

  // ── Equity ────────────────────────────────────────────────────────────────
  { code: '3000', name: "Owner's capital", type: 'EQUITY', group: 'Equity' },
  { code: '3100', name: "Owner's drawings", type: 'EQUITY', group: 'Equity', isContra: true },
  { code: '3200', name: 'Retained earnings', type: 'EQUITY', group: 'Equity', systemKey: 'RETAINED_EARNINGS' },
  { code: '3900', name: 'Opening balance equity', type: 'EQUITY', group: 'Equity', systemKey: 'OPENING_BALANCE' },

  // ── Revenue ───────────────────────────────────────────────────────────────
  { code: '4000', name: 'Food sales', type: 'REVENUE', group: 'Revenue', systemKey: 'REVENUE_FOOD' },
  { code: '4010', name: 'Beverage sales', type: 'REVENUE', group: 'Revenue' },
  { code: '4020', name: 'Delivery fee income', type: 'REVENUE', group: 'Revenue', systemKey: 'DELIVERY_INCOME' },
  { code: '4030', name: 'Catering income', type: 'REVENUE', group: 'Revenue', systemKey: 'CATERING_INCOME' },
  { code: '4040', name: 'Service charge income', type: 'REVENUE', group: 'Revenue' },
  { code: '4090', name: 'Discounts given', type: 'REVENUE', group: 'Revenue', isContra: true, systemKey: 'DISCOUNTS' },
  { code: '4100', name: 'Other income', type: 'REVENUE', group: 'Other income', systemKey: 'OTHER_INCOME' },

  // ── Cost of sales ─────────────────────────────────────────────────────────
  { code: '5000', name: 'Food cost', type: 'EXPENSE', group: 'Cost of sales' },
  { code: '5010', name: 'Beverage cost', type: 'EXPENSE', group: 'Cost of sales' },
  { code: '5020', name: 'Packaging cost', type: 'EXPENSE', group: 'Cost of sales' },
  { code: '5030', name: 'Wastage and spoilage', type: 'EXPENSE', group: 'Cost of sales' },

  // ── Operating expenses ────────────────────────────────────────────────────
  { code: '6000', name: 'Salaries and wages', type: 'EXPENSE', group: 'Staff costs' },
  { code: '6010', name: 'SSNIT employer contribution', type: 'EXPENSE', group: 'Staff costs' },
  { code: '6020', name: 'Staff meals and benefits', type: 'EXPENSE', group: 'Staff costs' },
  { code: '6030', name: 'Casual labour', type: 'EXPENSE', group: 'Staff costs' },
  { code: '6100', name: 'Rent', type: 'EXPENSE', group: 'Occupancy' },
  { code: '6110', name: 'Repairs and maintenance', type: 'EXPENSE', group: 'Occupancy' },
  { code: '6120', name: 'Cleaning and sanitation', type: 'EXPENSE', group: 'Occupancy' },
  { code: '6200', name: 'Electricity', type: 'EXPENSE', group: 'Utilities and gas' },
  { code: '6210', name: 'Water', type: 'EXPENSE', group: 'Utilities and gas' },
  { code: '6220', name: 'Cooking gas (LPG)', type: 'EXPENSE', group: 'Utilities and gas' },
  { code: '6230', name: 'Internet and phone', type: 'EXPENSE', group: 'Utilities and gas' },
  { code: '6300', name: 'Advertising and promotions', type: 'EXPENSE', group: 'Marketing' },
  { code: '6400', name: 'Delivery and rider costs', type: 'EXPENSE', group: 'Delivery and platform fees' },
  { code: '6410', name: 'Platform and payment processing fees', type: 'EXPENSE', group: 'Delivery and platform fees' },
  { code: '6420', name: 'Software subscriptions', type: 'EXPENSE', group: 'Delivery and platform fees' },
  { code: '6500', name: 'Bank charges', type: 'EXPENSE', group: 'Bank and MoMo charges' },
  { code: '6510', name: 'MoMo charges', type: 'EXPENSE', group: 'Bank and MoMo charges' },
  { code: '6600', name: 'Licences and permits', type: 'EXPENSE', group: 'Administration' },
  { code: '6610', name: 'Insurance', type: 'EXPENSE', group: 'Administration' },
  { code: '6620', name: 'Professional fees', type: 'EXPENSE', group: 'Administration' },
  { code: '6630', name: 'Kitchen and office supplies', type: 'EXPENSE', group: 'Administration' },
  { code: '6640', name: 'Transport', type: 'EXPENSE', group: 'Administration' },
  { code: '6700', name: 'Depreciation', type: 'EXPENSE', group: 'Depreciation' },
  { code: '6800', name: 'Cash over and short', type: 'EXPENSE', group: 'Other expenses', systemKey: 'CASH_OVER_SHORT' },
  { code: '6900', name: 'Miscellaneous expenses', type: 'EXPENSE', group: 'Other expenses', systemKey: 'MISC_EXPENSE' },
  { code: '6990', name: 'Rounding differences', type: 'EXPENSE', group: 'Other expenses', systemKey: 'ROUNDING' },
  { code: '7000', name: 'Interest and finance costs', type: 'EXPENSE', group: 'Finance costs' },
  { code: '8000', name: 'Income tax expense', type: 'EXPENSE', group: 'Income tax' },
];

export function defaultAccountFor(key: SystemAccountKey): string {
  const a = DEFAULT_CHART.find((x) => x.systemKey === key);
  if (!a) throw new Error(`No default account for ${key}`);
  return a.code;
}

/**
 * Where money RECEIVED at the till lands, by POS payment method. MoMo and card
 * receipts go to clearing accounts (F7) until a statement clears them; a method
 * the POS adds later falls back to `OTHER`.
 */
export const DEFAULT_RECEIPT_ACCOUNTS: Record<string, string> = {
  CASH: '1000',
  MOBILE_MONEY: '1100',
  CARD: '1120',
  ONLINE: '1130',
  OTHER: '1130',
};

/**
 * Where money PAID OUT for an expense comes from, by the expense's payment
 * method. Separate from receipts on purpose: a shop pays suppliers from its own
 * MoMo wallet or bank, not from the clearing account sales land in.
 */
export const DEFAULT_PAYMENT_ACCOUNTS: Record<string, string> = {
  CASH: '1000',
  MOBILE_MONEY: '1110',
  CARD: '1020',
  OTHER: '1020',
};

/**
 * Expense category (the `parentCategory` enum on a finance category) → ledger
 * account. A category without one, or one not listed, falls back by name and
 * then to Miscellaneous. A tenant can override any category in Settings.
 */
export const EXPENSE_CATEGORY_ACCOUNTS: Record<string, string> = {
  FOOD_PURCHASES: '5000',
  BEVERAGE_PURCHASES: '5010',
  PACKAGING: '5020',
  SALARIES: '6000',
  WAGES: '6000',
  PAYROLL_TAX: '6010',
  STAFF_BENEFITS: '6020',
  RENT: '6100',
  UTILITIES_ELECTRIC: '6200',
  UTILITIES_WATER: '6210',
  UTILITIES_GAS: '6220',
  UTILITIES_INTERNET: '6230',
  EQUIPMENT_MAINTENANCE: '6110',
  // Equipment is an asset, not a running cost — the expense screen records it,
  // the ledger capitalises it.
  EQUIPMENT_PURCHASE: '1500',
  CLEANING_SUPPLIES: '6120',
  KITCHEN_SUPPLIES: '6630',
  OFFICE_SUPPLIES: '6630',
  ADVERTISING: '6300',
  PROMOTIONS: '6300',
  INSURANCE: '6610',
  LICENSES_PERMITS: '6600',
  PROFESSIONAL_FEES: '6620',
  BANK_CHARGES: '6500',
  SOFTWARE_SUBSCRIPTIONS: '6420',
  DELIVERY_COSTS: '6400',
  PETTY_CASH: '6900',
  MISCELLANEOUS: '6900',
};

/** Name-based fallback for categories created without an enum bucket. */
export function accountForCategoryName(name: string, type: 'INCOME' | 'EXPENSE'): string {
  const n = name.toLowerCase();
  if (type === 'INCOME') {
    if (n.includes('catering')) return '4030';
    if (n.includes('delivery')) return '4020';
    return '4100';
  }
  if (n.includes('utilit') || n.includes('electric')) return '6200';
  if (n.includes('water')) return '6210';
  if (n.includes('gas')) return '6220';
  if (n.includes('rent')) return '6100';
  if (n.includes('salar') || n.includes('wage')) return '6000';
  if (n.includes('transport')) return '6640';
  if (n.includes('food')) return '5000';
  if (n.includes('drink') || n.includes('beverage')) return '5010';
  if (n.includes('packag')) return '5020';
  return '6900';
}
