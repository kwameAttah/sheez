/// Plain-language, per-page help content shown by the "?" guide button.
///
/// Content is keyed by route path and resolved with a LONGEST-prefix match, so
/// sub-routes (`/settings/branches`) inherit their parent's guide and specific
/// keys (`/reports/kitchen`) win over shorter ones (`/reports`).
library;

class GuideStep {
  const GuideStep(this.title, this.body);
  final String title;
  final String body;
}

class PageGuide {
  const PageGuide({
    required this.title,
    required this.intro,
    this.steps = const [],
    this.tips = const [],
  });

  final String title;
  final String intro;
  final List<GuideStep> steps;
  final List<String> tips;
}

/// The guide whose registered path is the longest prefix of [location], or null
/// when no page guide applies (e.g. splash/login/unknown routes).
PageGuide? guideFor(String location) {
  PageGuide? best;
  var bestLen = -1;
  for (final entry in kPageGuides.entries) {
    final key = entry.key;
    if ((location == key || location.startsWith(key)) && key.length > bestLen) {
      best = entry.value;
      bestLen = key.length;
    }
  }
  return best;
}

// Authored, page-accurate help. Copy is intentionally plain and short — written
// for a restaurant owner with no software background.
const Map<String, PageGuide> kPageGuides = {
  '/dashboard': PageGuide(
    title: 'Dashboard',
    intro: 'Your morning glance at how the shop is doing today.',
    steps: [
      GuideStep('Read the top cards',
          'Today\'s sales, Transactions, This week and Low stock give you the numbers at a glance.'),
      GuideStep('Open your register',
          'If it says no open POS session, tap Open POS to start selling for the day.'),
      GuideStep('See best sellers',
          'The Top products list shows which dishes are moving, like jollof or banku.'),
      GuideStep('Watch low stock',
          'The Low stock card warns you when items are running down so you can restock in time.'),
    ],
    tips: [
      'These numbers cover today only — use Reports for last week or last month.',
    ],
  ),
  '/pos': PageGuide(
    title: 'Point of Sale',
    intro: 'This is your till. Ring up sales, take payment and print receipts here.',
    steps: [
      GuideStep('Open a session',
          'Tap Open session and enter the cash already in your drawer as the opening cash.'),
      GuideStep('Add items',
          'Tap a product to add it to the sale. Use the Search products box or the category chips to find things fast.'),
      GuideStep('Check the cart',
          'The Current sale panel lists what the customer is buying. Tap Clear to start over.'),
      GuideStep('Take payment',
          'Tap Charge, pick the payment method (cash or mobile money), then tap Complete sale.'),
      GuideStep('Give the receipt',
          'Print the receipt, or type the customer phone to send an SMS receipt.'),
      GuideStep('Close at day end',
          'Tap Close on the session bar when you finish selling for the day.'),
    ],
    tips: [
      'Switch to the Online Orders tab to turn website orders into sales.',
      'For cash, type the Amount tendered and the app shows the change to give.',
    ],
  ),
  '/sales': PageGuide(
    title: 'Sales',
    intro: 'A record of every sale you have made. Look back, reprint or cancel a sale here.',
    steps: [
      GuideStep('Pick a period',
          'Use Today, Week, Month or Custom to choose which sales you want to see.'),
      GuideStep('Read the totals',
          'The Revenue, Transactions and Avg sale cards summarise the period you picked.'),
      GuideStep('Open a sale', 'Tap any sale in the list to see its items and totals.'),
      GuideStep('Reprint if needed',
          'Inside a sale, tap Print receipt to give the customer another copy.'),
      GuideStep('Cancel a mistake',
          'Tap Void this sale, type a reason and confirm — this puts the stock back.'),
    ],
    tips: [
      'Voiding cannot be undone, so only void a sale that was truly wrong.',
    ],
  ),
  '/tables': PageGuide(
    title: 'Tables',
    intro: 'Set up your dine-in tables and track which ones are free or busy.',
    steps: [
      GuideStep('Add a table',
          'Tap the Table button, then fill in the Number and Capacity (how many seats).'),
      GuideStep('Name it if you like',
          'The Name is optional — use it for spots like "Patio" or "VIP".'),
      GuideStep('Change status',
          'Tap a table card to mark it free, occupied or whatever fits.'),
    ],
    tips: [
      'Turn on the table selector in Settings so cashiers can attach a table to each order.',
    ],
  ),
  '/delivery': PageGuide(
    title: 'Delivery',
    intro: 'Manage delivery orders, the areas you deliver to, and your riders.',
    steps: [
      GuideStep('See live orders',
          'The Orders tab shows every delivery. Tap New order to add a phone order yourself.'),
      GuideStep('Track an order',
          'Tap an order to Update status and Assign driver as it moves along.'),
      GuideStep('Set your zones',
          'On the Zones tab tap Zone to add an area with its Delivery fee and Min order.'),
      GuideStep('Check your riders',
          'The Drivers tab lists your riders and how many deliveries each has done.'),
    ],
    tips: [
      'Riders are added under Users — a new driver shows up here automatically.',
    ],
  ),
  '/kds': PageGuide(
    title: 'Kitchen Display',
    intro: 'The kitchen screen. New orders appear here so cooks know what to make.',
    steps: [
      GuideStep('Watch new tickets',
          'Orders land under New. The tabs All, New, Preparing and Ready sort them by stage.'),
      GuideStep('Start cooking', 'Tap Start preparing when a cook picks up a ticket.'),
      GuideStep('Mark it ready',
          'Tap Mark ready when the food is done, then Mark served when it goes out.'),
      GuideStep('Turn on sound',
          'Tap the volume icon so a sound plays each time a new order arrives.'),
      GuideStep('Look back',
          'The History tab shows orders already served or cleared today.'),
    ],
    tips: [
      'Keep this screen open on a tablet in the kitchen all day.',
    ],
  ),
  '/kitchen': PageGuide(
    title: 'Kitchen',
    intro: 'Track the raw ingredients you buy and the batches you cook, so food costs and portions stay accurate.',
    steps: [
      GuideStep('List your ingredients',
          'On the Ingredients tab tap Ingredient to add a raw good like rice or oil, with its unit and cost.'),
      GuideStep('Receive deliveries',
          'Open an ingredient and tap Receive stock each time a supplier delivers, so stock goes up.'),
      GuideStep('Write a recipe',
          'On the Recipes tab tap Recipe to link a dish to its ingredients and set the yield — how many plates one full cook makes.'),
      GuideStep('Record a cook',
          'On the Preparations tab tap Batch when you cook. This takes the ingredients out of stock for the whole pot.'),
      GuideStep('Cook again tomorrow',
          'Next morning tap the Cook again arrow on yesterday\'s batch to record the same cook in one tap.'),
      GuideStep('Log spoilage',
          'On the Waste tab tap Log waste when ingredients spoil or get thrown away.'),
    ],
    tips: [
      'Recipe amounts are for one full batch of the yield, not one plate.',
      'Turn on "Deduct kitchen batches on sale" in Settings so selling a dish lowers the cooked batch.',
    ],
  ),
  '/products': PageGuide(
    title: 'Products',
    intro: 'Your menu. Add the dishes and drinks you sell and set their prices.',
    steps: [
      GuideStep('Add a product',
          'Tap Add, then enter the Name and the Selling price — those are the required fields.'),
      GuideStep('Add a photo',
          'Use Choose from media to give the item a picture customers will see.'),
      GuideStep('Sort it', 'Pick a Category so the item sits in the right group on the POS.'),
      GuideStep('Choose stock tracking',
          'Turn Track stock ON for countable items like bottled drinks, and OFF for made-to-order food.'),
      GuideStep('Find anything',
          'Use the search box to find a product by name, SKU or barcode.'),
    ],
    tips: [
      'Leave Track stock OFF for jollof, banku and other cooked dishes — the Kitchen handles those.',
    ],
  ),
  '/categories': PageGuide(
    title: 'Categories',
    intro: 'Groups that keep your menu tidy, like Food, Drinks or Sides.',
    steps: [
      GuideStep('Create a group',
          'Tap New category and give it a Name, for example "Soft Drinks".'),
      GuideStep('Give it a colour',
          'Pick a Colour so the group is easy to spot on the POS.'),
      GuideStep('Nest it if needed',
          'Use Main category to place this group under a bigger one like Food or Drinks.'),
      GuideStep('Edit or remove',
          'Tap a category to rename it, or delete one you no longer use.'),
    ],
    tips: [
      'Assign each product to a category so the POS menu stays easy to browse.',
    ],
  ),
  '/inventory': PageGuide(
    title: 'Inventory',
    intro: 'See how much stock you have and record changes when it goes up or down.',
    steps: [
      GuideStep('Check stock levels',
          'The Stock levels tab lists each product with its count and any Low or Out warning.'),
      GuideStep('Adjust a count',
          'Tap Adjust on a product, choose the Type, enter the Quantity and Save adjustment.'),
      GuideStep('Add or subtract',
          'A positive quantity adds stock; use a negative value to take some away.'),
      GuideStep('See the history',
          'The Adjustments tab shows every stock movement you have recorded.'),
    ],
    tips: [
      'Made-to-order food keeps Track stock OFF, so it will not appear here — that is normal.',
    ],
  ),
  '/media': PageGuide(
    title: 'Media Library',
    intro: 'A shared folder of images you can reuse for products and your online store.',
    steps: [
      GuideStep('Upload an image', 'Tap Upload and choose a photo from your device.'),
      GuideStep('Find a picture', 'Use the search box to find an image by its filename.'),
      GuideStep('Reuse it',
          'When adding a product, pick Choose from media to use an image from here.'),
      GuideStep('Tidy up',
          'Tap an image and use Delete to remove ones you no longer need.'),
    ],
    tips: [
      'Clear, bright photos make your online menu look more appetising.',
    ],
  ),
  '/customers': PageGuide(
    title: 'Customers',
    intro: 'Keep a phonebook of your regulars to track their orders and reach them by SMS.',
    steps: [
      GuideStep('Add a customer',
          'Tap the Customer button and enter their Name and Phone.'),
      GuideStep('Find someone',
          'Use the search box to look up a customer by name or phone.'),
      GuideStep('See their history',
          'Tap a customer to view their Orders, Spent and Last order.'),
      GuideStep('Manage SMS consent',
          'In their details, the SMS marketing toggle controls whether they receive marketing texts.'),
    ],
    tips: [
      'Use Bulk import (the top icon) to add many customers at once from a file.',
      'Group customers so you can text just one set, like your delivery regulars.',
    ],
  ),
  '/coupons': PageGuide(
    title: 'Coupons',
    intro: 'Discount codes you can run as promotions for your customers.',
    steps: [
      GuideStep('Create a code',
          'Tap Coupon and enter a Code such as SAVE10 and a Name.'),
      GuideStep('Choose the deal',
          'Pick a Type — a percentage off, an amount off, free delivery or a free item.'),
      GuideStep('Save it', 'Tap Create coupon to make the code live.'),
      GuideStep('Pause or retire',
          'Use the row menu to Mark a coupon Active, Paused or Archived.'),
    ],
    tips: [
      'Turn on coupons in Settings so cashiers can apply a code at checkout.',
    ],
  ),
  '/sms': PageGuide(
    title: 'SMS Marketing',
    intro: 'Send text messages to your customers about offers and news.',
    steps: [
      GuideStep('Check your wallet',
          'The Wallet tab shows your SMS balance. Tap Top up wallet to add more when it runs low.'),
      GuideStep('Start a campaign',
          'On the Campaigns tab tap Campaign, give it a name and type your message.'),
      GuideStep('Choose who gets it',
          'Pick your Audience segments — the customer groups that will receive the text.'),
      GuideStep('Save and send',
          'Tap Create draft, then Send. The app shows the total cost before you confirm.'),
      GuideStep('Reuse messages',
          'Save wording you use often on the Templates tab.'),
    ],
    tips: [
      'Each message costs credits, so check the cost preview before you tap Send now.',
    ],
  ),
  '/gifts': PageGuide(
    title: 'Gift Packages',
    intro: 'Bundle products together into gift packages customers can buy.',
    steps: [
      GuideStep('Create a package', 'Tap Package, then enter a Name and a Price.'),
      GuideStep('Add products',
          'Open the package and add the items you want to include in the bundle.'),
      GuideStep('Sell it',
          'Active packages can be sold in the POS and on your online store.'),
    ],
    tips: [
      'Great for festive seasons — bundle drinks and treats into one gift.',
    ],
  ),
  '/feedback': PageGuide(
    title: 'Feedback',
    intro: 'Ask customers what they think and read their answers in one place.',
    steps: [
      GuideStep('Get a form fast',
          'On the Forms tab tap Add starter forms to load ready-made forms, or Start from scratch.'),
      GuideStep('Turn one on', 'Toggle a form Active so customers can fill it in.'),
      GuideStep('Edit questions',
          'Use the row menu to Edit a form and change its questions.'),
      GuideStep('Read replies',
          'The Responses tab shows every answer customers have sent.'),
    ],
    tips: [
      'Show a feedback form on your online store so customers can rate their meal.',
    ],
  ),
  '/public-links': PageGuide(
    title: 'Online Store',
    intro: 'Your public ordering link. Customers scan the QR code to see your menu and order — no app needed.',
    steps: [
      GuideStep('Share your link',
          'Tap Share link to send your ordering page by WhatsApp or SMS.'),
      GuideStep('Print the QR code',
          'Tap Share QR image to get a code you can print and place on tables.'),
      GuideStep('Preview it',
          'Tap Preview to see exactly what customers see when they open the link.'),
      GuideStep('Choose what shows',
          'Under What customers see, toggle Place Order, Give Feedback and Gift Packages on or off.'),
      GuideStep('Track visits',
          'The Performance cards show Visits, Orders and how many turn into sales.'),
    ],
    tips: [
      'Tap the link itself to copy it — then paste it into your social media bio.',
    ],
  ),
  '/expenses': PageGuide(
    title: 'Expenses',
    intro: 'Track the money going out of your business so you know your real profit.',
    steps: [
      GuideStep('Log a cost',
          'Tap Record on the Transactions tab to enter an expense or some income.'),
      GuideStep('Sort your spending',
          'Use the Categories tab to set up groups like Rent, Gas or Salaries.'),
      GuideStep('See the picture',
          'The Report tab shows your sales revenue, expenses and net profit for the month.'),
      GuideStep('Filter the list',
          'Use the chips and the category dropdown to narrow down what you see.'),
    ],
    tips: [
      'Ingredient purchases you record in the Kitchen appear here automatically — do not type them twice.',
    ],
  ),
  '/daily-cash': PageGuide(
    title: 'Daily Cash',
    intro: 'Count your cash drawer at the start and end of each day so nothing goes missing.',
    steps: [
      GuideStep('Start the day',
          'Tap Start day and enter the Opening cash already in your drawer.'),
      GuideStep('Let it track',
          'As you sell, the app adds up cash sales and cash expenses for the day.'),
      GuideStep('Count at close',
          'Tap Reconcile drawer and enter the Counted cash you physically have.'),
      GuideStep('Check the variance',
          'The Variance shows if the drawer is over or short against what was expected.'),
    ],
    tips: [
      'If the count does not match, add a note explaining the difference before you save.',
    ],
  ),
  '/budgets': PageGuide(
    title: 'Budgets',
    intro: 'Set a spending plan for each category and see how you track against it.',
    steps: [
      GuideStep('Pick the month',
          'Use the arrows at the top to move to the month you want to plan.'),
      GuideStep('Add a budget',
          'Tap New budget, choose a Category and enter the Amount you plan to spend.'),
      GuideStep('Watch your spend',
          'Each budget shows how much is remaining, or how much you are over by.'),
    ],
    tips: [
      'Budgets use the categories from your Expenses, so set those up first.',
    ],
  ),
  '/vendors': PageGuide(
    title: 'Vendors & Invoices',
    intro: 'Keep a list of your suppliers and track the bills you owe them.',
    steps: [
      GuideStep('Add a supplier',
          'On the Vendors tab tap Vendor and enter their Name, Contact person and Phone.'),
      GuideStep('Track bills',
          'The Invoices tab shows supplier bills and how much is still due on each.'),
      GuideStep('See what you owe',
          'Each invoice shows the amount due and its due date so nothing is forgotten.'),
    ],
    tips: [
      'Record supplier bills here to see your total payables at a glance.',
    ],
  ),
  '/credits': PageGuide(
    title: 'Credits',
    intro: 'Your SMS credit balance and the top-up packages you can buy.',
    steps: [
      GuideStep('Check your balance',
          'The card at the top shows your Available credits, plus what you have Purchased and Used.'),
      GuideStep('Pick a package',
          'Browse the Top-up packages to see how many credits each one gives.'),
      GuideStep('Pay online',
          'Open the web app and tap a package to pay with Paystack using mobile money or a card.'),
      GuideStep('See your history',
          'Recent activity lists your past top-ups and usage.'),
    ],
    tips: [
      'Credits are used when you send marketing SMS, so top up before a big campaign.',
    ],
  ),
  '/reports/performance': PageGuide(
    title: 'Performance Report',
    intro: 'The big picture of your sales, and the days your shop is busiest.',
    steps: [
      GuideStep('Choose a period',
          'Use Day, Month, Year, All or Custom to set the time you want to review.'),
      GuideStep('Read the summary',
          'The Revenue, Orders and Avg order cards tell you how much you sold.'),
      GuideStep('Find busy days',
          'The Busiest days calendar shades the days with the most orders — darker means busier.'),
      GuideStep('Tap a day',
          'Tap any day on the calendar to see how many orders it had.'),
    ],
    tips: [
      'Use the busiest days to plan staff and cooking for your peak times.',
    ],
  ),
  '/reports/products': PageGuide(
    title: 'Product Sales',
    intro: 'See which dishes and drinks sell the most.',
    steps: [
      GuideStep('Set the period', 'Pick Day, Month, Year, All or Custom at the top.'),
      GuideStep('See top sellers',
          'The Top products list ranks items by how many were sold.'),
      GuideStep('Compare groups',
          'Sales by category shows the share each menu group brings in.'),
    ],
    tips: [
      'Your slowest sellers may be worth dropping or promoting.',
    ],
  ),
  '/reports/payments': PageGuide(
    title: 'Payments Report',
    intro: 'See how customers pay you — cash versus mobile money and more.',
    steps: [
      GuideStep('Set the period', 'Choose Day, Month, Year, All or Custom at the top.'),
      GuideStep('Compare methods',
          'Payment methods shows how much came in through each way of paying.'),
      GuideStep('Check the count',
          'Each method shows the number of transactions behind it.'),
    ],
    tips: [
      'This helps you know how much cash to expect in the drawer each day.',
    ],
  ),
  '/reports/customers': PageGuide(
    title: 'Top Customers',
    intro: 'See who your best customers are by how much they spend.',
    steps: [
      GuideStep('Set the period', 'Pick Day, Month, Year, All or Custom at the top.'),
      GuideStep('See the ranking',
          'The Top customers list shows your biggest spenders and their order counts.'),
    ],
    tips: [
      'Reward your top customers with a coupon or a thank-you SMS.',
    ],
  ),
  '/reports/stock': PageGuide(
    title: 'Stock Levels',
    intro: 'A quick look at the products running low, so you can restock in time.',
    steps: [
      GuideStep('See low items',
          'The Low stock list shows products that have dropped near or below their minimum.'),
      GuideStep('Check the minimum',
          'Each row shows the min level you set, so you know when to reorder.'),
      GuideStep('Restock',
          'Buy more, then record it under Inventory or the Kitchen so counts go back up.'),
    ],
    tips: [
      'Only products with Track stock ON appear here.',
    ],
  ),
  '/reports/shift': PageGuide(
    title: 'Shift Report',
    intro: 'A full report for one register shift — even one that runs past midnight. Also known as a Z-report.',
    steps: [
      GuideStep('Choose a session',
          'Tap Choose a session and pick the register shift you want to review.'),
      GuideStep('Read the sales',
          'The Sales section shows Revenue, Orders and Avg order for that shift.'),
      GuideStep('Check the cash',
          'Cash reconciliation compares the Opening, Expected and Closing cash, and any over or short.'),
      GuideStep('See the detail',
          'Scroll down for Top products, Sales by category and Payment methods for the shift.'),
    ],
    tips: [
      'Cash figures for a shift only complete after the session is closed.',
    ],
  ),
  '/reports/kitchen': PageGuide(
    title: 'Kitchen Report',
    intro: 'See what your food really costs you and how much you lose to waste.',
    steps: [
      GuideStep('Set the period', 'Pick Day, Month, Year, All or Custom at the top.'),
      GuideStep('Read food cost',
          'Food cost % is what your ingredients cost as a share of sales — lower is better.'),
      GuideStep('See ingredient use',
          'Ingredient usage lists how much of each raw good was used.'),
      GuideStep('Check waste',
          'The Waste section shows the Value lost and groups it By reason.'),
    ],
    tips: [
      'Most kitchens aim for a food cost around 30 to 35 percent.',
      'A high waste value is a sign to cook smaller batches.',
    ],
  ),
  '/users': PageGuide(
    title: 'Users',
    intro: 'Staff accounts. Add your workers and decide what each one can do.',
    steps: [
      GuideStep('Add a worker',
          'Tap the User button and enter their Name, Email and a Temporary password.'),
      GuideStep('Give a role',
          'Pick a Role — this sets what the worker is allowed to do in the app.'),
      GuideStep('Reset a password',
          'Tap the reset icon on a user to give them a new password if they are locked out.'),
      GuideStep('Turn off access',
          'Use Deactivate account when someone leaves, instead of deleting them.'),
    ],
    tips: [
      'Give each worker their own login so you can see who did what.',
    ],
  ),
  '/roles': PageGuide(
    title: 'Roles & Permissions',
    intro: 'Decide what each type of worker — Manager, Cashier, Driver, Kitchen — is allowed to do.',
    steps: [
      GuideStep('Pick a role', 'Tap a role chip such as Cashier or Manager at the top.'),
      GuideStep('Set permissions', 'Switch each permission on or off for that role.'),
      GuideStep('Save', 'Tap Save to apply the changes to everyone with that role.'),
    ],
    tips: [
      'Give cashiers only what they need — leave settings and reports to managers.',
    ],
  ),
  '/settings': PageGuide(
    title: 'Settings',
    intro: 'Set up your shop — its details, tax, and which features are switched on.',
    steps: [
      GuideStep('Enter store details',
          'Fill in your Store name, Address and Phone under Store details.'),
      GuideStep('Set tax and currency',
          'Under Tax & currency set your Currency symbol and Tax rate, and whether to Charge tax on sales.'),
      GuideStep('Switch features on',
          'Under POS & feature toggles turn things like coupons, SMS receipts or the Expenses module on or off.'),
      GuideStep('Choose stock behaviour',
          'Under Inventory, Track stock controls whether sales reduce stock automatically.'),
      GuideStep('Link kitchen to sales',
          'Turn on Deduct kitchen batches on sale so selling a dish lowers its cooked batch.'),
      GuideStep('Save',
          'Tap Save changes at the bottom to keep everything you set.'),
    ],
    tips: [
      'Turn Track stock OFF for made-to-order food and keep it ON for bottled drinks.',
      'Open Receipt layout & printing to set up your receipt and printer.',
    ],
  ),
};
