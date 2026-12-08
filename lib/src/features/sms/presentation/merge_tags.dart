/// The merge tags a marketing campaign message can contain.
///
/// This list is the client-side mirror of the server's
/// `smsTemplateService.resolveVariables` (`server/src/services/sms-template.service.ts`).
/// If a tag is added there, add it here too — a tag the server does not know is
/// not an error, it is simply left in the text and delivered to the customer
/// verbatim, so the composer warns about anything not on this list.
library;

/// One supported `{{tag}}`, with what it resolves to and a sample value used for
/// the composer's live preview.
class MergeTag {
  const MergeTag({
    required this.token,
    required this.label,
    required this.description,
    required this.sample,
    this.requiresCoupon = false,
  });

  /// The literal text inserted into the message, e.g. `{{name}}`.
  final String token;

  /// Short label for the insert chip.
  final String label;

  /// What it becomes when the message is sent.
  final String description;

  /// Stand-in used to render the preview.
  final String sample;

  /// Only resolves when a coupon is attached to the campaign. Without one the
  /// server leaves `{{coupon_code}}` in the message and every customer is texted
  /// the literal braces.
  final bool requiresCoupon;

  String get name => token.replaceAll(RegExp(r'[{}]'), '');
}

const List<MergeTag> kMergeTags = [
  MergeTag(
    token: '{{name}}',
    label: 'Customer name',
    description: "The customer's name",
    sample: 'Ama Mensah',
  ),
  MergeTag(
    token: '{{store_name}}',
    label: 'Store name',
    description: 'Your store name',
    sample: 'Your store',
  ),
  MergeTag(
    token: '{{phone}}',
    label: 'Phone',
    description: "The customer's phone number",
    sample: '0244123456',
  ),
  MergeTag(
    token: '{{order_url}}',
    label: 'Order link',
    description: 'A link to your online store',
    sample: 'sheez-app.web.app/order/your-store',
  ),
  MergeTag(
    token: '{{coupon_code}}',
    label: 'Coupon code',
    description: 'The code of the coupon attached below',
    sample: 'SAVE10',
    requiresCoupon: true,
  ),
];

/// Matches any `{{tag}}`, so the composer can flag ones the server won't resolve.
final RegExp kAnyTagPattern = RegExp(r'\{\{\s*([a-zA-Z0-9_]+)\s*\}\}');

/// Tag names in [message] that the server has no substitution for. They are sent
/// to customers exactly as typed, braces and all — `{{first_name}}` being the
/// classic one, since it is valid in ORDER templates but not in campaigns.
List<String> unknownTagsIn(String message) {
  final known = kMergeTags.map((t) => t.name).toSet();
  return kAnyTagPattern
      .allMatches(message)
      .map((m) => m.group(1)!)
      .where((name) => !known.contains(name))
      .toSet()
      .toList();
}

/// Renders [message] the way a customer will see it, substituting each tag with a
/// realistic sample. Used for the composer's live preview only — the authoritative
/// cost comes from the server, which resolves the tags per recipient.
String renderPreview(
  String message, {
  required String storeName,
  required String orderUrl,
  String? couponCode,
}) {
  var out = message;
  for (final tag in kMergeTags) {
    final value = switch (tag.token) {
      '{{store_name}}' => storeName,
      '{{order_url}}' => orderUrl,
      // With no coupon attached the server leaves the tag untouched, so the
      // preview must show the braces too rather than quietly inventing a code.
      '{{coupon_code}}' => couponCode,
      _ => tag.sample,
    };
    if (value != null) out = out.replaceAll(tag.token, value);
  }
  return out;
}
