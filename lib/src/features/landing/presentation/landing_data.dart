import 'package:flutter/material.dart';

/// Static content for the public landing page (`/`), ported verbatim from the
/// web client's `client/src/features/landing/LandingPage.tsx` data arrays.
///
/// Lucide-react icons are mapped to their closest Material equivalents.

/// Accent used by feature pills and benefit icon tiles.
enum LandingTone { brand, sage }

/// A feature showcase row (screenshot + copy + bullet list).
class LandingFeature {
  const LandingFeature({
    required this.title,
    required this.pill,
    required this.pillTone,
    required this.image,
    required this.description,
    required this.bullets,
  });

  final String title;
  final String pill;
  final LandingTone pillTone;
  final String image;
  final String description;
  final List<String> bullets;
}

/// A "Why goFoodBase" benefit card.
class LandingBenefit {
  const LandingBenefit({
    required this.icon,
    required this.title,
    required this.description,
    required this.tone,
  });

  final IconData icon;
  final String title;
  final String description;
  final LandingTone tone;
}

/// A "Built for every food business" card.
class LandingBusiness {
  const LandingBusiness({
    required this.icon,
    required this.title,
    required this.description,
  });

  final IconData icon;
  final String title;
  final String description;
}

/// A phone mockup in the mobile/QR section.
class LandingPhone {
  const LandingPhone({required this.image, required this.caption});

  final String image;
  final String caption;
}

const String kLandingAssets = 'assets/landing';

const List<LandingFeature> kLandingFeatures = [
  LandingFeature(
    title: 'Point of Sale',
    pill: 'Offline Ready',
    pillTone: LandingTone.sage,
    image: '$kLandingAssets/pos.png',
    description:
        'Fast, offline-ready point of sale. Ring up orders in seconds with a beautiful product grid.',
    bullets: [
      'Product grid organized by categories',
      'Quick search by name or SKU',
      'Real-time cart with automatic tax calculation',
    ],
  ),
  LandingFeature(
    title: 'Smart Checkout',
    pill: 'Multi-channel',
    pillTone: LandingTone.brand,
    image: '$kLandingAssets/checkout.png',
    description:
        'Dine-in, takeaway, or delivery — handle every order type with one tap checkout.',
    bullets: [
      'Three order types in a single flow',
      'Table selection for dine-in service',
      'Kitchen notes and customer linking',
    ],
  ),
  LandingFeature(
    title: 'Sales Tracking',
    pill: 'Real-time',
    pillTone: LandingTone.brand,
    image: '$kLandingAssets/sales.png',
    description:
        'Every transaction at your fingertips. Full history with powerful filters.',
    bullets: [
      'Receipt-level detail with payment type',
      'Date range and payment method filters',
      'Void and refund with full audit trail',
    ],
  ),
  LandingFeature(
    title: 'Reports & Analytics',
    pill: '20+ Reports',
    pillTone: LandingTone.sage,
    image: '$kLandingAssets/reports.png',
    description: '20+ built-in reports covering every aspect of your business.',
    bullets: [
      'Sales heatmap and revenue trends',
      'Inventory valuation and stock movement',
      'Customer growth and tier analysis',
    ],
  ),
  LandingFeature(
    title: 'Customer Management',
    pill: 'CRM Built-in',
    pillTone: LandingTone.brand,
    image: '$kLandingAssets/customers.png',
    description:
        'Know your customers by name and spending tier. Build lasting relationships.',
    bullets: [
      'Automatic tier progression (New → VIP)',
      'Order history and lifetime value tracking',
      'Search by name, phone, or email',
    ],
  ),
];

const List<LandingBenefit> kLandingBenefits = [
  LandingBenefit(
    icon: Icons.wifi_off_rounded,
    title: 'Works Offline',
    description: 'Never lose a sale. POS works without internet.',
    tone: LandingTone.sage,
  ),
  LandingBenefit(
    icon: Icons.smartphone_rounded,
    title: 'Mobile Money',
    description: 'Accept cash, mobile money & card payments.',
    tone: LandingTone.brand,
  ),
  LandingBenefit(
    icon: Icons.local_shipping_outlined,
    title: 'Delivery Tracking',
    description: 'Assign drivers and track orders in real time.',
    tone: LandingTone.sage,
  ),
  LandingBenefit(
    icon: Icons.soup_kitchen_outlined,
    title: 'Kitchen Display',
    description: 'Orders go straight to the kitchen screen.',
    tone: LandingTone.brand,
  ),
  LandingBenefit(
    icon: Icons.local_offer_outlined,
    title: 'Coupons & Discounts',
    description: 'Create promotions that drive repeat business.',
    tone: LandingTone.sage,
  ),
  LandingBenefit(
    icon: Icons.sms_outlined,
    title: 'SMS Marketing',
    description: 'Send targeted campaigns to your customers.',
    tone: LandingTone.brand,
  ),
];

const List<LandingBusiness> kLandingBusinesses = [
  LandingBusiness(
    icon: Icons.bolt_rounded,
    title: 'Quick Service',
    description: 'Shawarma, burgers, fried rice spots',
  ),
  LandingBusiness(
    icon: Icons.restaurant_rounded,
    title: 'Restaurants',
    description: 'Sit-down dining and cafes',
  ),
  LandingBusiness(
    icon: Icons.cake_rounded,
    title: 'Bakeries',
    description: 'Pastry shops and cake shops',
  ),
  LandingBusiness(
    icon: Icons.local_fire_department_rounded,
    title: 'Street Food',
    description: 'Food trucks, market stalls, vendors',
  ),
  LandingBusiness(
    icon: Icons.local_cafe_rounded,
    title: 'Specialty',
    description: 'Juice bars, health food, grills',
  ),
  LandingBusiness(
    icon: Icons.groups_rounded,
    title: 'Catering',
    description: 'Event food and bulk orders',
  ),
];

const List<LandingPhone> kLandingPhones = [
  LandingPhone(image: '$kLandingAssets/menu.png', caption: 'QR Welcome'),
  LandingPhone(image: '$kLandingAssets/orders.png', caption: 'Menu & Ordering'),
  LandingPhone(image: '$kLandingAssets/feedback.png', caption: 'Instant Feedback'),
];

/// Business types offered in the sign-up lead form.
const List<String> kBusinessTypes = [
  'Quick Service',
  'Restaurant',
  'Bakery',
  'Street Food',
  'Specialty',
  'Catering',
  'Other',
];
