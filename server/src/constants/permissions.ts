// Shared permission definitions — single source of truth used by both
// tenant-provisioning and permission-sync logic.

export const permissionDefs = [
  { key: 'dashboard.view', name: 'View Dashboard', group: 'Dashboard' },
  // Per-widget dashboard data visibility. `dashboard.view` grants the PAGE;
  // these gate the individual figures on it (server omits the data AND the
  // client hides the card), so a tenant can e.g. let a cashier open the
  // dashboard yet keep the whole store's weekly takings off their screen.
  { key: 'dashboard.sales_today', name: "View Today's Sales & Session", group: 'Dashboard' },
  { key: 'dashboard.sales_trends', name: 'View Weekly & Monthly Sales', group: 'Dashboard' },
  { key: 'dashboard.low_stock', name: 'View Low-Stock Alerts', group: 'Dashboard' },
  { key: 'dashboard.top_products', name: 'View Top Products', group: 'Dashboard' },
  { key: 'products.view', name: 'View Products', group: 'Products' },
  { key: 'products.create', name: 'Create Products', group: 'Products' },
  { key: 'products.edit', name: 'Edit Products', group: 'Products' },
  { key: 'products.delete', name: 'Delete Products', group: 'Products' },
  { key: 'categories.manage', name: 'Manage Categories', group: 'Categories' },
  { key: 'pos.access', name: 'Access POS', group: 'POS' },
  { key: 'pos.sessions.view_all', name: 'View All Sessions', group: 'POS' },
  { key: 'pos.sessions.manage', name: 'Open & Close Sessions', group: 'POS' },
  { key: 'pos.sales.void', name: 'Void Sales', group: 'POS' },
  { key: 'kds.access', name: 'Access Kitchen Display', group: 'Kitchen Display' },
  { key: 'sales.view', name: 'View Sales', group: 'Sales' },
  { key: 'sales.export', name: 'Export Sales', group: 'Sales' },
  { key: 'inventory.view', name: 'View Inventory', group: 'Inventory' },
  { key: 'inventory.adjust', name: 'Adjust Stock', group: 'Inventory' },
  { key: 'customers.view', name: 'View Customers', group: 'Customers' },
  { key: 'customers.create', name: 'Create Customers', group: 'Customers' },
  { key: 'customers.edit', name: 'Edit Customers', group: 'Customers' },
  { key: 'customers.delete', name: 'Delete Customers', group: 'Customers' },
  { key: 'customers.manage_tiers', name: 'Manage Customer Tiers', group: 'Customers' },
  { key: 'customers.manage_groups', name: 'Manage Customer Groups', group: 'Customers' },
  { key: 'delivery.view', name: 'View Delivery Orders', group: 'Delivery' },
  { key: 'delivery.create', name: 'Create Delivery Orders', group: 'Delivery' },
  { key: 'delivery.assign', name: 'Assign Drivers', group: 'Delivery' },
  { key: 'delivery.update_status', name: 'Update Delivery Status', group: 'Delivery' },
  { key: 'users.view', name: 'View Users', group: 'Users' },
  { key: 'users.create', name: 'Create Users', group: 'Users' },
  { key: 'users.edit', name: 'Edit Users', group: 'Users' },
  { key: 'users.delete', name: 'Delete Users', group: 'Users' },
  { key: 'settings.view', name: 'View Settings', group: 'Settings' },
  { key: 'settings.edit', name: 'Edit Settings', group: 'Settings' },
  { key: 'reports.view', name: 'View Reports', group: 'Reports' },
  { key: 'messaging.manage', name: 'Manage Messaging', group: 'Messaging' },
  { key: 'feedback.manage', name: 'Manage Feedback', group: 'Feedback' },
  { key: 'gifts.view', name: 'View Gift Packages', group: 'Gifts' },
  { key: 'gifts.create', name: 'Create Gift Packages', group: 'Gifts' },
  { key: 'gifts.edit', name: 'Edit Gift Packages', group: 'Gifts' },
  { key: 'gifts.delete', name: 'Delete Gift Packages', group: 'Gifts' },
  { key: 'coupons.view', name: 'View Coupons', group: 'Coupons' },
  { key: 'coupons.create', name: 'Create Coupons', group: 'Coupons' },
  { key: 'coupons.edit', name: 'Edit Coupons', group: 'Coupons' },
  { key: 'coupons.delete', name: 'Delete Coupons', group: 'Coupons' },
  { key: 'feature_flags.manage', name: 'Manage Feature Flags', group: 'Feature Flags' },
  { key: 'billing.view', name: 'View Billing', group: 'Billing' },
  { key: 'billing.manage', name: 'Manage Billing', group: 'Billing' },
  { key: 'media.view', name: 'View Media', group: 'Media' },
  { key: 'media.upload', name: 'Upload Media', group: 'Media' },
  { key: 'media.delete', name: 'Delete Media', group: 'Media' },
  { key: 'public_links.view', name: 'View Public Link Analytics', group: 'Public Links' },
  { key: 'private_orders.view', name: 'View Private Orders', group: 'Private Orders' },
  { key: 'private_orders.manage', name: 'Manage Private Ordering (links, availability, refunds)', group: 'Private Orders' },
  // WhatsApp inbox (feature `whatsapp_inbox`, OFF by default). Reading it means
  // reading customers' private messages and payment slips, so both keys land on
  // OWNER only — they are excluded from `managerKeys` below. The owner grants
  // them on the Roles page to whoever should answer the shop's WhatsApp.
  { key: 'whatsapp_inbox.view', name: 'Read the WhatsApp Inbox (messages & attachments)', group: 'WhatsApp Inbox' },
  { key: 'whatsapp_inbox.reply', name: 'Reply in the WhatsApp Inbox', group: 'WhatsApp Inbox' },
  // Meal programmes (feature `meal_programmes`, OFF by default). These read and
  // change children's names and their guardians' phone numbers, so they too
  // land on OWNER only and are granted on the Roles page.
  { key: 'meal_programmes.view', name: 'View Meal Programmes (members & guardians)', group: 'Meal Programmes' },
  { key: 'meal_programmes.manage', name: 'Manage Meal Programmes (schools, members, uploads)', group: 'Meal Programmes' },
  // The person at the serving line: opens the day's list and records a meal
  // handed over. It cannot reverse one or change anyone's details.
  { key: 'meal_programmes.serve', name: 'Serve Meals (the serving list)', group: 'Meal Programmes' },
  // Money in. `finance` checks a payment against the statement and records it;
  // `approve` is the second person for moving or refunding a child's credit.
  // Kept apart so the one who asks is never the one who approves.
  { key: 'meal_programmes.finance', name: 'Verify Meal Payments & Record Receipts', group: 'Meal Programmes' },
  { key: 'meal_programmes.approve', name: 'Approve Credit Transfers, Refunds & Receipt Reversals', group: 'Meal Programmes' },
  // Abandoned checkouts (pay-online orders the customer never paid for). Both
  // keys land on OWNER and MANAGER only — `ownerKeys`/`managerKeys` are derived
  // from the full set below, while CASHIER/DRIVER/KITCHEN are explicit
  // allow-lists, so no matrix edit is needed to keep this off the counter.
  // Deliberate: ringing customers back, and pushing an UNPAID order to the
  // register, is a supervisor's call.
  { key: 'abandoned_checkouts.view', name: 'View Abandoned Checkouts', group: 'Abandoned Checkouts' },
  { key: 'abandoned_checkouts.manage', name: 'Work Abandoned Checkouts (stages, notes, accept unpaid order)', group: 'Abandoned Checkouts' },
  { key: 'modifiers.view', name: 'View Product Modifiers', group: 'Products' },
  { key: 'modifiers.manage', name: 'Manage Product Modifiers', group: 'Products' },
  { key: 'branches.view', name: 'View Branches', group: 'Branches' },
  { key: 'branches.view_all', name: 'View All Branches & Comparison', group: 'Branches' },
  { key: 'branches.manage', name: 'Manage Branches & Staff Assignment', group: 'Branches' },
  // Finance accounting (double-entry ledger) — gated by the `finance_accounting`
  // platform feature, OFF by default. view = read the books; post = raise manual
  // journals and run the auto-poster; approve = the four-eyes second signature;
  // manage = chart of accounts, limits, and closing/locking/reopening periods
  // (the PRD's "Finance Manager" privilege). Managers get view + post only:
  // approving and period control default to the OWNER, who can grant them on
  // the Roles page (that is how a separate Finance Manager is set up).
  { key: 'accounting.view', name: 'View the Books (ledger & reports)', group: 'Accounting' },
  { key: 'accounting.post', name: 'Post Manual Journals', group: 'Accounting' },
  { key: 'accounting.approve', name: 'Approve Journals & Till Differences', group: 'Accounting' },
  { key: 'accounting.manage', name: 'Manage Accounts, Limits & Periods', group: 'Accounting' },
];

const allPermKeys = permissionDefs.map((p) => p.key);

// Platform/account-level controls the business OWNER does NOT get — only
// SYSTEM_ADMIN may see, grant, or hold these (legacy ADMIN is tenant-side
// staff and is filtered out along with OWNER by the permissions routes).
//
// `branches.manage` sits here because branch SETUP is provisioning, not a shop
// setting (see branches.routes.ts). Those routes are role-gated to SYSTEM_ADMIN
// alone, so this KEY no longer authorizes anything on its own — listing it here
// keeps the now-dead toggle out of the shop's Roles UI and off new OWNERs.
// Tenants that already exist keep a stale OWNER grant (role grants are seeded
// additive-only and never revoked), which is inert precisely because the gate is
// the role guard and not this key.
export const systemOnlyKeys = ['feature_flags.manage', 'billing.manage', 'branches.manage'];

// Managers keep branches.view / branches.view_all (the switcher and cross-branch
// reports); the system-only filter drops branches.manage for them for free.
const managerKeys = allPermKeys.filter(
  (k) =>
    !k.startsWith('users.') &&
    k !== 'settings.edit' &&
    k !== 'accounting.approve' &&
    k !== 'accounting.manage' &&
    !k.startsWith('whatsapp_inbox.') &&
    !k.startsWith('meal_programmes.') &&
    !systemOnlyKeys.includes(k),
);
// A cashier who is given the dashboard (dashboard.view is added per-tenant, it
// is NOT in this base set) sees only their own shift's numbers — today's sales
// and the open session. Weekly/monthly takings, low-stock and top products stay
// off until an admin grants them per role. OWNER/MANAGER get all four dashboard
// data keys for free via the allPermKeys filters above.
const cashierKeys = ['pos.access', 'pos.sessions.manage', 'dashboard.sales_today'];
const driverKeys = ['delivery.view', 'delivery.update_status'];
const kitchenKeys = ['products.view', 'inventory.view', 'inventory.adjust', 'pos.access', 'sales.view', 'kds.access'];

// OWNER runs the whole business: everything except the platform/system controls.
const ownerKeys = allPermKeys.filter((k) => !systemOnlyKeys.includes(k));

export const roleMatrix = [
  { role: 'SYSTEM_ADMIN', keys: allPermKeys },
  { role: 'OWNER', keys: ownerKeys },
  { role: 'MANAGER', keys: managerKeys },
  { role: 'CASHIER', keys: cashierKeys },
  { role: 'DRIVER', keys: driverKeys },
  { role: 'KITCHEN', keys: kitchenKeys },
];
