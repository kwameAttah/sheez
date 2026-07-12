/// Ready-made campaign messages, so "Use template" is useful on day one.
///
/// Five of the six live stores have no saved marketing template at all, so a
/// picker that only ever listed saved ones was an empty sheet — and the merge
/// tags stayed undiscovered. These are the starting points; anything a store
/// writes and saves from the Templates tab shows up above them.
///
/// KEEP THE TEXT PLAIN ASCII. A single curly quote, em dash or ellipsis forces
/// the whole message out of GSM-7 and into UCS-2, which cuts a single SMS part
/// from 160 characters to 70 — i.e. it silently doubles what a send costs.
library;

class StarterTemplate {
  const StarterTemplate({
    required this.name,
    required this.content,
    this.needsCoupon = false,
  });

  final String name;
  final String content;

  /// Uses `{{coupon_code}}`, so a coupon has to be attached or the customer is
  /// texted the literal braces. The composer blocks the send either way; this
  /// just lets the picker warn first.
  final bool needsCoupon;
}

const List<StarterTemplate> kStarterTemplates = [
  StarterTemplate(
    name: 'Weekend special',
    content:
        'Hi {{name}}! Fresh from the grill at {{store_name}} this weekend. '
        'Order now: {{order_url}}',
  ),
  StarterTemplate(
    name: 'Discount code',
    content:
        'Hi {{name}}, use code {{coupon_code}} for a discount at {{store_name}} '
        'today. Order: {{order_url}}',
    needsCoupon: true,
  ),
  StarterTemplate(
    name: 'New on the menu',
    content:
        'Hi {{name}}! Something new just landed on the menu at {{store_name}}. '
        'Come and taste it: {{order_url}}',
  ),
  StarterTemplate(
    name: 'We miss you',
    content:
        "Hi {{name}}, it's been a while! Your favourite is still waiting at "
        '{{store_name}}. Order: {{order_url}}',
  ),
  StarterTemplate(
    name: 'Closing soon today',
    content:
        "Hi {{name}}, we're taking orders until 6pm today at {{store_name}}. "
        'Get yours in: {{order_url}}',
  ),
  StarterTemplate(
    name: 'Open on the holiday',
    content:
        'Hi {{name}}, {{store_name}} is open through the holiday. Beat the '
        'queue and order ahead: {{order_url}}',
  ),
];
