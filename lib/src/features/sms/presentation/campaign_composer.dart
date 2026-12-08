import 'dart:async';
import 'dart:math' as math;

import 'package:collection/collection.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/feature_flags/feature_flags_provider.dart';
import '../../../core/network/api_exception.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/utils/sms_parts.dart';
import '../../../core/widgets/skeletons.dart';
import '../../../models/coupon.dart';
import '../../../models/enums.dart';
import '../../../models/sms.dart';
import '../../coupons/data/coupons_repository.dart';
import '../../pre_orders/data/pre_orders_models.dart';
import '../../pre_orders/data/pre_orders_repository.dart';
import '../../settings/data/settings_repository.dart';
import '../data/sms_repository.dart';
import 'merge_tags.dart';
import 'starter_templates.dart';

/// Below this width the composer is a full-height sheet; at or above it, a large
/// two-pane dialog. A campaign is a spend decision — the audience, the resolved
/// message and the wallet maths all have to be visible at once to make it, which
/// does not fit in a phone-width column on a desktop screen.
const double _kWideBreakpoint = 900;

/// Active coupons, so `{{coupon_code}}` has something to resolve to. Without an
/// attached coupon the server leaves the tag in the text and every customer is
/// texted the literal braces.
final _campaignCouponsProvider =
    FutureProvider.autoDispose<List<Coupon>>((ref) async {
  final page = await ref.watch(couponsRepositoryProvider).list();
  return page.items.where((c) => c.status == CouponStatus.active).toList();
});

/// Active private-ordering links this store can point customers to, so the
/// "Order link" tag can offer them alongside the main storefront link. Empty
/// unless the Pre-Orders module is BOTH entitled (platform feature) AND switched
/// on (tenant toggle) — a store without private ordering simply gets the store
/// link, and the fetch is skipped rather than 403-ing.
final _campaignOrderLinksProvider =
    FutureProvider.autoDispose<List<PrivateLink>>((ref) async {
  if (!ref.watch(privateOrderingEntitledProvider)) return const [];
  final config = await ref.watch(preOrdersConfigProvider.future);
  if (!config.enabled) return const [];
  final links = await ref.watch(preOrdersLinksProvider.future);
  return links.where((l) => l.isActive).toList();
});

/// What the composer did, so the caller knows whether to refresh the wallet too.
///
/// [topUp] means the user bailed out to go and top up: the composer cannot switch
/// tabs itself (it lives in a dialog route, above the DefaultTabController), so it
/// reports the intent and the Campaigns tab does the navigating.
enum CampaignOutcome { draft, scheduled, sent, topUp }

/// Opens the campaign composer. Pass an existing [campaign] to edit it (only
/// drafts are editable); omit it to compose a new one. Returns what the composer
/// committed, or null if dismissed.
Future<CampaignOutcome?> showCampaignComposer(
  BuildContext context, {
  SmsCampaign? campaign,
}) {
  if (MediaQuery.sizeOf(context).width >= _kWideBreakpoint) {
    return showDialog<CampaignOutcome>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _ComposerDialog(campaign: campaign),
    );
  }
  return showModalBottomSheet<CampaignOutcome>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: Colors.white,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
    ),
    builder: (_) => FractionallySizedBox(
      heightFactor: 0.94,
      child: CampaignComposer(wide: false, campaign: campaign),
    ),
  );
}

class _ComposerDialog extends StatelessWidget {
  const _ComposerDialog({this.campaign});

  final SmsCampaign? campaign;

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    return Dialog(
      insetPadding: const EdgeInsets.all(24),
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      child: SizedBox(
        width: math.min(1120, size.width - 48),
        height: math.min(820, size.height - 48),
        child: CampaignComposer(wide: true, campaign: campaign),
      ),
    );
  }
}

/// Compose a campaign and commit it three ways: save it as a draft, schedule it,
/// or send it now.
///
/// Everything that costs money is priced live. Each edit to the message, the
/// audience or the coupon re-asks the server for the authoritative bill —
/// recipients, exact parts (merge tags resolved per recipient), total cost, and
/// what the wallet is left with — and Send stays disabled until the wallet
/// actually covers it.
class CampaignComposer extends ConsumerStatefulWidget {
  const CampaignComposer({super.key, required this.wide, this.campaign});

  final bool wide;

  /// The draft being edited, or null when composing a new campaign.
  final SmsCampaign? campaign;

  @override
  ConsumerState<CampaignComposer> createState() => _CampaignComposerState();
}

class _CampaignComposerState extends ConsumerState<CampaignComposer> {
  final _name = TextEditingController();
  final _message = TextEditingController();
  final _messageFocus = FocusNode();
  final Set<String> _segmentIds = {};
  String? _couponId;

  /// Delivery channel: 'SMS' | 'WHATSAPP'. WhatsApp is only offered when the shop
  /// has a connected number.
  String _channel = 'SMS';

  bool _saving = false;
  String? _error;

  SmsCostPreview? _preview;
  bool _previewLoading = false;
  String? _previewError;
  Timer? _debounce;

  /// Guards against a slow early response overwriting a newer one.
  int _previewSeq = 0;

  bool get _isEdit => widget.campaign != null;

  @override
  void initState() {
    super.initState();
    // Editing: seed the fields from the draft so it opens pre-filled. The coupon
    // is only re-attached once the active-coupons list loads (see _couponPicker),
    // so a coupon that has since gone inactive can't crash the dropdown.
    final c = widget.campaign;
    if (c != null) {
      _name.text = c.name;
      _message.text = c.message;
      _segmentIds.addAll(c.segmentIds);
      _couponId = c.couponId;
      _channel = c.channel;
    }
    // Price immediately, so the wallet balance is on screen from the first frame
    // rather than appearing only once they have typed something.
    _loadPreview();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _name.dispose();
    _message.dispose();
    _messageFocus.dispose();
    super.dispose();
  }

  // ── Live pricing ──────────────────────────────────────────────────────────

  void _schedulePreview() {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 450), _loadPreview);
  }

  Future<void> _loadPreview() async {
    final seq = ++_previewSeq;
    if (mounted) setState(() => _previewLoading = true);
    try {
      final preview = await ref.read(smsRepositoryProvider).previewCampaignCost(
            message: _message.text,
            segmentIds: _segmentIds.toList(),
            couponId: _couponId,
            channel: _channel,
          );
      if (!mounted || seq != _previewSeq) return;
      setState(() {
        _preview = preview;
        _previewError = null;
        _previewLoading = false;
      });
    } on ApiException catch (e) {
      if (!mounted || seq != _previewSeq) return;
      setState(() {
        _previewError = e.message;
        _previewLoading = false;
      });
    }
  }

  // ── Validation ────────────────────────────────────────────────────────────

  /// Reasons the campaign cannot even be saved as a draft.
  List<String> get _draftBlockers => [
        if (_name.text.trim().isEmpty) 'Give the campaign a name',
        if (_message.text.trim().isEmpty) 'Write a message',
        if (_segmentIds.isEmpty) 'Choose at least one audience',
      ];

  /// Reasons it cannot be SENT or SCHEDULED. A draft can be saved with these
  /// outstanding — they only have to be clean before anyone is actually texted.
  List<String> get _sendBlockers {
    final p = _preview;
    final message = _message.text;
    return [
      ..._draftBlockers,
      for (final tag in unknownTagsIn(message))
        'Nothing replaces {{$tag}} — customers would be texted it as typed',
      if (message.contains('{{coupon_code}}') && _couponId == null)
        'Attach a coupon below, or remove {{coupon_code}} — otherwise it is sent as typed',
      if (p != null && !p.smsEnabled)
        'SMS sending is switched off for this store',
      if (p != null && _segmentIds.isNotEmpty && p.recipientCount == 0)
        'Nobody in this audience has opted in to SMS',
      if (p != null && p.recipientCount > 0 && !p.hasSufficientBalance)
        'Top up ${Formatters.money(p.deficit)} — the wallet cannot cover this send',
      if (_previewError != null) 'Could not price this campaign: $_previewError',
    ];
  }

  // ── Actions ───────────────────────────────────────────────────────────────

  /// Writes the composer's current content and returns the campaign id, or null
  /// if the call failed (the error is already on screen). Creates a new campaign
  /// (optionally already scheduled via [scheduledAt]) or, in edit mode, updates
  /// the existing draft in place.
  Future<String?> _persist({DateTime? scheduledAt}) async {
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final repo = ref.read(smsRepositoryProvider);
      if (_isEdit) {
        await repo.updateCampaign(
          widget.campaign!.id,
          name: _name.text.trim(),
          message: _message.text.trim(),
          segmentIds: _segmentIds.toList(),
          couponId: _couponId,
          channel: _channel,
        );
        return widget.campaign!.id;
      }
      final campaign = await repo.createCampaign(
        name: _name.text.trim(),
        message: _message.text.trim(),
        segmentIds: _segmentIds.toList(),
        scheduledAt: scheduledAt,
        channel: _channel,
      );
      return campaign.id;
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
      return null;
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _saveDraft() async {
    if (await _persist() == null) return;
    _finish(CampaignOutcome.draft, _isEdit ? 'Changes saved.' : 'Draft saved.');
  }

  Future<void> _schedule() async {
    final when = await _pickDateTime();
    if (when == null) return;

    if (_isEdit) {
      // Save the edits first, then flip the draft to SCHEDULED via the dedicated
      // endpoint. A plain update stores the send time but leaves it a DRAFT,
      // which processScheduled never picks up — so scheduling has to go through
      // scheduleCampaign, not the content update.
      if (await _persist() == null) return;
      setState(() {
        _saving = true;
        _error = null;
      });
      try {
        await ref
            .read(smsRepositoryProvider)
            .scheduleCampaign(widget.campaign!.id, when);
      } on ApiException catch (e) {
        if (mounted) {
          setState(() {
            _saving = false;
            _error = e.message;
          });
        }
        return;
      }
      if (mounted) setState(() => _saving = false);
    } else if (await _persist(scheduledAt: when) == null) {
      return;
    }

    _finish(
      CampaignOutcome.scheduled,
      'Scheduled for ${Formatters.dateTime(when)}.',
    );
  }

  Future<void> _sendNow() async {
    final p = _preview;
    if (p == null) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Send this campaign?'),
        content: Text(
          'This texts ${Formatters.number(p.recipientCount)} '
          '${p.recipientCount == 1 ? 'customer' : 'customers'} and takes '
          '${Formatters.money(p.totalCost)} from the SMS wallet now. '
          'It cannot be undone.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Send now'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    // Save, then send. A send that fails (the server rate-limits to one per
    // minute) leaves the draft behind rather than losing the work — it shows up
    // in the list with a Send button.
    final id = await _persist();
    if (id == null) return;

    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await ref.read(smsRepositoryProvider).sendCampaign(id);
      _finish(CampaignOutcome.sent, 'Campaign is sending.');
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = _isEdit
            ? '${e.message} — your changes were saved, send it from the list.'
            : '${e.message} — saved as a draft, send it from the list.';
      });
    }
  }

  void _finish(CampaignOutcome outcome, String message) {
    if (!mounted) return;
    // Resolve the messenger BEFORE popping — afterwards this element is
    // deactivated and the lookup throws.
    final messenger = ScaffoldMessenger.of(context);
    Navigator.pop(context, outcome);
    messenger.showSnackBar(SnackBar(content: Text(message)));
  }

  Future<DateTime?> _pickDateTime() async {
    final now = DateTime.now();
    final date = await showDatePicker(
      context: context,
      initialDate: now.add(const Duration(hours: 1)),
      firstDate: now,
      lastDate: now.add(const Duration(days: 365)),
      helpText: 'Send on',
    );
    if (date == null || !mounted) return null;
    final time = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.fromDateTime(now.add(const Duration(hours: 1))),
      helpText: 'Send at',
    );
    if (time == null || !mounted) return null;

    final when =
        DateTime(date.year, date.month, date.day, time.hour, time.minute);
    if (!when.isAfter(DateTime.now())) {
      setState(() => _error = 'Pick a time in the future.');
      return null;
    }
    return when;
  }

  /// Inserts [token] at the cursor (replacing any selection), then puts the caret
  /// after it — so tapping a tag chip mid-sentence does the obvious thing instead
  /// of appending to the end.
  void _insertTag(String token) {
    final text = _message.text;
    final selection = _message.selection;
    final start = selection.isValid ? selection.start : text.length;
    final end = selection.isValid ? selection.end : text.length;

    _message.value = TextEditingValue(
      text: text.replaceRange(start, end, token),
      selection: TextSelection.collapsed(offset: start + token.length),
    );
    _messageFocus.requestFocus();
    setState(() {});
    _schedulePreview();
  }

  /// One "Insert a tag" chip. Two tags are validated so the message can't point
  /// at something that isn't there:
  ///  • Coupon code is disabled until an active coupon exists — otherwise
  ///    `{{coupon_code}}` is texted as literal braces (nothing resolves it).
  ///  • Order link opens a picker when the store also has active private-ordering
  ///    links, so the user chooses which to drop in (the storefront tag or a
  ///    specific link's URL). With no private links it just inserts the tag.
  Widget _tagChip(
    MergeTag tag, {
    required bool hasActiveCoupons,
    required List<PrivateLink> orderLinks,
  }) {
    if (tag.requiresCoupon && !hasActiveCoupons) {
      return Tooltip(
        message: 'Create a coupon first — there is nothing for '
            '${tag.token} to resolve to.',
        child: ActionChip(
          avatar: const Icon(Icons.add_rounded, size: 15),
          label: Text(tag.label),
          onPressed: null, // disabled: no active coupon to attach
        ),
      );
    }

    final picksLink = tag.token == '{{order_url}}' && orderLinks.isNotEmpty;
    return Tooltip(
      message: picksLink
          ? 'Choose which link to add'
          : '${tag.token} → ${tag.description}',
      child: ActionChip(
        avatar: Icon(picksLink ? Icons.expand_more_rounded : Icons.add_rounded,
            size: 15),
        label: Text(tag.label),
        onPressed: _saving
            ? null
            : picksLink
                ? () => _pickOrderLink(orderLinks)
                : () => _insertTag(tag.token),
      ),
    );
  }

  /// Lets the user pick which order link to drop in: the storefront (the
  /// `{{order_url}}` tag, resolved per recipient) or one of the store's active
  /// private-ordering links (its literal URL).
  Future<void> _pickOrderLink(List<PrivateLink> links) async {
    final choice = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      constraints: const BoxConstraints(maxWidth: 640),
      builder: (_) => _OrderLinkPickerSheet(links: links),
    );
    if (choice == null || !mounted) return;
    _insertTag(choice);
  }

  Future<void> _pickTemplate() async {
    final content = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      constraints: const BoxConstraints(maxWidth: 640),
      builder: (_) => const _TemplatePickerSheet(),
    );
    if (content == null || !mounted) return;

    _message.text = content;
    _message.selection = TextSelection.collapsed(offset: content.length);
    setState(() {});
    _schedulePreview();
  }

  // ── Build ─────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final wide = widget.wide;
    return Column(
      children: [
        _header(),
        const Divider(height: 1),
        Expanded(
          child: wide
              ? Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(flex: 5, child: _composePane()),
                    const VerticalDivider(width: 1),
                    SizedBox(width: 372, child: _spendPane()),
                  ],
                )
              : ListView(
                  padding: EdgeInsets.zero,
                  children: [
                    _composePane(scrollable: false),
                    const Divider(height: 1),
                    _spendPane(scrollable: false),
                  ],
                ),
        ),
        const Divider(height: 1),
        _footer(),
      ],
    );
  }

  Widget _header() => Padding(
        padding: const EdgeInsets.fromLTRB(20, 16, 12, 14),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(_isEdit ? 'Edit campaign' : 'New campaign',
                      style: AppTypography.display(size: 22)),
                  const SizedBox(height: 2),
                  const Text(
                    'Write it, see what it costs, then send or schedule.',
                    style:
                        TextStyle(fontSize: 12.5, color: AppColors.charcoal500),
                  ),
                ],
              ),
            ),
            IconButton(
              tooltip: 'Close',
              icon: const Icon(Icons.close_rounded),
              onPressed: _saving ? null : () => Navigator.pop(context),
            ),
          ],
        ),
      );

  Widget _composePane({bool scrollable = true}) {
    final parts = calculateSmsParts(_message.text);
    // Gate the two tags that can point at something that doesn't exist: the
    // coupon tag needs an active coupon to resolve, and the order-link tag offers
    // a picker only when the store actually has private links to choose between.
    final hasActiveCoupons =
        ref.watch(_campaignCouponsProvider).valueOrNull?.isNotEmpty ?? false;
    final orderLinks = ref.watch(_campaignOrderLinksProvider).valueOrNull ??
        const <PrivateLink>[];
    final content = Padding(
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            controller: _name,
            onChanged: (_) => setState(() {}),
            textInputAction: TextInputAction.next,
            decoration: const InputDecoration(
              labelText: 'Campaign name',
              helperText: 'Only you see this — it names the campaign in reports.',
              border: OutlineInputBorder(),
            ),
          ),
          _channelSelector(),
          const SizedBox(height: 20),
          Row(
            children: [
              Text('Message', style: AppTypography.display(size: 15)),
              const Spacer(),
              TextButton.icon(
                onPressed: _saving ? null : _pickTemplate,
                icon: const Icon(Icons.sticky_note_2_outlined, size: 18),
                label: const Text('Use template'),
              ),
            ],
          ),
          const SizedBox(height: 6),
          TextField(
            controller: _message,
            focusNode: _messageFocus,
            maxLines: widget.wide ? 8 : 5,
            onChanged: (_) {
              setState(() {});
              _schedulePreview();
            },
            decoration: const InputDecoration(
              hintText: 'Hi {{name}}, we have something for you today…',
              border: OutlineInputBorder(),
              alignLabelWithHint: true,
            ),
          ),
          const SizedBox(height: 8),
          _charCounter(parts),
          const SizedBox(height: 16),
          Text('Insert a tag', style: AppTypography.display(size: 15)),
          const SizedBox(height: 2),
          const Text(
            'Each customer gets their own version, filled in when it sends.',
            style: TextStyle(fontSize: 12.5, color: AppColors.charcoal500),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              for (final tag in kMergeTags)
                _tagChip(tag,
                    hasActiveCoupons: hasActiveCoupons, orderLinks: orderLinks),
            ],
          ),
          const SizedBox(height: 20),
          _couponPicker(),
          const SizedBox(height: 20),
          Text('Audience', style: AppTypography.display(size: 15)),
          const SizedBox(height: 2),
          const Text(
            'Only customers who opted in to SMS are counted.',
            style: TextStyle(fontSize: 12.5, color: AppColors.charcoal500),
          ),
          const SizedBox(height: 8),
          _audienceChips(),
        ],
      ),
    );

    if (!scrollable) return content;
    return SingleChildScrollView(child: content);
  }

  Widget _charCounter(SmsPartsResult parts) {
    final p = _preview;
    final footer = p?.optOutFooter ?? true;
    return DefaultTextStyle(
      style: const TextStyle(fontSize: 12, color: AppColors.charcoal500),
      child: Row(
        children: [
          Text(parts.parts == 0
              ? '0 characters'
              : '${parts.charCount} characters · ${parts.parts} '
                  'SMS part${parts.parts == 1 ? '' : 's'} · ${parts.encoding}'),
          const Spacer(),
          if (footer)
            const Tooltip(
              message:
                  'Every campaign message ends with "Reply STOP to opt out". '
                  'It is part of the message, so it counts towards the parts you pay for.',
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.info_outline_rounded,
                      size: 13, color: AppColors.charcoal400),
                  SizedBox(width: 4),
                  Text('+ opt-out footer'),
                ],
              ),
            ),
        ],
      ),
    );
  }

  /// Channel picker (SMS vs WhatsApp). Only rendered when the shop has a
  /// connected WhatsApp number — otherwise the campaign is SMS and there's no
  /// choice to make. Switching re-prices, since WhatsApp bills per message.
  Widget _channelSelector() {
    final config = ref.watch(smsConfigProvider).valueOrNull;
    final whatsappReady =
        config != null && config.whatsappEnabled && config.whatsappConnected;
    // If WhatsApp isn't available but a draft was set to it, fall back to SMS.
    if (!whatsappReady) {
      if (_channel != 'SMS') {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) setState(() => _channel = 'SMS');
        });
      }
      return const SizedBox.shrink();
    }
    return Padding(
      padding: const EdgeInsets.only(top: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Channel', style: AppTypography.display(size: 15)),
          const SizedBox(height: 6),
          SegmentedButton<String>(
            segments: const [
              ButtonSegment(
                value: 'SMS',
                label: Text('SMS'),
                icon: Icon(Icons.sms_outlined, size: 16),
              ),
              ButtonSegment(
                value: 'WHATSAPP',
                label: Text('WhatsApp'),
                icon: Icon(Icons.chat_rounded, size: 16),
              ),
            ],
            selected: {_channel},
            onSelectionChanged: _saving
                ? null
                : (s) {
                    setState(() => _channel = s.first);
                    _loadPreview();
                  },
          ),
          if (_channel == 'WHATSAPP')
            const Padding(
              padding: EdgeInsets.only(top: 6),
              child: Text(
                'Sent from your connected WhatsApp number, paced to protect it. '
                'Only opted-in customers are messaged.',
                style: TextStyle(fontSize: 12, color: AppColors.charcoal500),
              ),
            ),
        ],
      ),
    );
  }

  Widget _couponPicker() {
    final coupons = ref.watch(_campaignCouponsProvider);
    final usesCouponTag = _message.text.contains('{{coupon_code}}');

    return coupons.when(
      loading: () => const SkeletonField(),
      error: (_, __) => const SizedBox.shrink(),
      data: (list) {
        if (list.isEmpty && !usesCouponTag) return const SizedBox.shrink();
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Coupon', style: AppTypography.display(size: 15)),
            const SizedBox(height: 2),
            Text(
              list.isEmpty
                  ? 'No active coupons — create one first, or remove {{coupon_code}}.'
                  : 'Attach one to make {{coupon_code}} work in the message.',
              style: const TextStyle(
                  fontSize: 12.5, color: AppColors.charcoal500),
            ),
            const SizedBox(height: 8),
            if (list.isNotEmpty)
              DropdownButtonFormField<String?>(
                // A draft's saved coupon may since have gone inactive and dropped
                // out of `list`; showing it as the value would trip the "exactly
                // one item" assertion, so fall back to "No coupon" when it's gone.
                initialValue:
                    list.any((c) => c.id == _couponId) ? _couponId : null,
                isExpanded: true,
                decoration: const InputDecoration(
                  isDense: true,
                  border: OutlineInputBorder(),
                ),
                hint: const Text('No coupon'),
                items: [
                  const DropdownMenuItem(value: null, child: Text('No coupon')),
                  for (final c in list)
                    DropdownMenuItem(
                      value: c.id,
                      child: Text('${c.code} — ${c.name}',
                          overflow: TextOverflow.ellipsis),
                    ),
                ],
                onChanged: _saving
                    ? null
                    : (v) {
                        setState(() => _couponId = v);
                        _schedulePreview();
                      },
              ),
          ],
        );
      },
    );
  }

  Widget _audienceChips() {
    final segments = ref.watch(smsSegmentsProvider);
    return segments.when(
      loading: () => const SkeletonField(),
      error: (_, __) => const Text(
        'Could not load audiences.',
        style: TextStyle(fontSize: 12.5, color: AppColors.danger),
      ),
      data: (list) {
        if (list.isEmpty) {
          return const Text(
            'No audiences yet — create a customer segment first.',
            style: TextStyle(fontSize: 12.5, color: AppColors.charcoal500),
          );
        }
        return Wrap(
          spacing: 8,
          runSpacing: 6,
          children: [
            for (final seg in list)
              FilterChip(
                avatar: Icon(_segmentTypeIcon(seg.type), size: 16),
                tooltip: seg.typeLabel,
                label: Text('${seg.name} (${seg.customerCount})'),
                selected: _segmentIds.contains(seg.id),
                onSelected: _saving
                    ? null
                    : (selected) {
                        setState(() {
                          if (selected) {
                            _segmentIds.add(seg.id);
                          } else {
                            _segmentIds.remove(seg.id);
                          }
                        });
                        _schedulePreview();
                      },
              ),
          ],
        );
      },
    );
  }

  // ── Right rail: what they'll get, and what it costs ────────────────────────

  Widget _spendPane({bool scrollable = true}) {
    final content = Padding(
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text('Preview', style: AppTypography.display(size: 15)),
          const SizedBox(height: 8),
          _messagePreview(),
          const SizedBox(height: 24),
          Text('Spend', style: AppTypography.display(size: 15)),
          const SizedBox(height: 8),
          _spendCard(),
          const SizedBox(height: 16),
          _checklist(),
        ],
      ),
    );

    final pane = Container(
      color: AppColors.cream50,
      child: scrollable ? SingleChildScrollView(child: content) : content,
    );
    return pane;
  }

  Widget _messagePreview() {
    final store = ref.watch(storeSettingsProvider).valueOrNull;
    final config = ref.watch(smsConfigProvider).valueOrNull;
    final coupons = ref.watch(_campaignCouponsProvider).valueOrNull;
    final coupon = _couponId == null
        ? null
        : coupons?.where((c) => c.id == _couponId).firstOrNull;

    final storeName = store?.name ?? 'Your store';
    final sender = config?.hubtelSenderId ?? storeName;
    final body = renderPreview(
      _message.text,
      storeName: storeName,
      orderUrl: 'sheez-app.web.app/order',
      couponCode: coupon?.code,
    );
    final showFooter = _preview?.optOutFooter ?? true;

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppColors.charcoal200),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.sms_outlined,
                  size: 14, color: AppColors.charcoal400),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  'From $sender',
                  style: const TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                      color: AppColors.charcoal500),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: AppColors.brand50,
              borderRadius: const BorderRadius.only(
                topLeft: Radius.circular(4),
                topRight: Radius.circular(14),
                bottomLeft: Radius.circular(14),
                bottomRight: Radius.circular(14),
              ),
            ),
            child: body.trim().isEmpty
                ? const Text(
                    'Your message appears here.',
                    style: TextStyle(
                        fontSize: 13,
                        fontStyle: FontStyle.italic,
                        color: AppColors.charcoal400),
                  )
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(body,
                          style: const TextStyle(
                              fontSize: 13.5,
                              height: 1.35,
                              color: AppColors.charcoal700)),
                      if (showFooter) ...[
                        const SizedBox(height: 6),
                        const Text(
                          'Reply STOP to opt out',
                          style: TextStyle(
                              fontSize: 13.5,
                              height: 1.35,
                              color: AppColors.charcoal400),
                        ),
                      ],
                    ],
                  ),
          ),
        ],
      ),
    );
  }

  Widget _spendCard() {
    final p = _preview;
    final loading = _previewLoading && p == null;

    if (loading) {
      return const SizedBox(height: 150, child: SkeletonLines(lines: 4));
    }
    if (p == null) {
      return Text(
        _previewError ?? 'Costs appear once you pick an audience.',
        style: TextStyle(
            fontSize: 12.5,
            color: _previewError != null
                ? AppColors.danger
                : AppColors.charcoal500),
      );
    }

    final short = p.recipientCount > 0 && !p.hasSufficientBalance;
    final partsLabel = p.recipientCount == 0
        ? '—'
        : p.partsVary
            ? '${p.minPartsPerRecipient}–${p.maxPartsPerRecipient} each · '
                '${Formatters.number(p.totalParts)} total'
            : '${p.maxPartsPerRecipient} each · '
                '${Formatters.number(p.totalParts)} total';

    return Opacity(
      // Dim while a newer figure is on its way, so a stale number is never read
      // as the current one.
      opacity: _previewLoading ? 0.55 : 1,
      child: Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
              color: short ? AppColors.danger : AppColors.charcoal200),
        ),
        child: Column(
          children: [
            _spendRow('Recipients', Formatters.number(p.recipientCount)),
            _spendRow('SMS parts', partsLabel),
            _spendRow('Cost per part', Formatters.money(p.costPerSms)),
            const Divider(height: 18),
            Row(
              children: [
                const Text('Total cost',
                    style: TextStyle(
                        fontSize: 13, fontWeight: FontWeight.w600)),
                const Spacer(),
                Text(
                  Formatters.money(p.totalCost),
                  style: AppTypography.display(
                      size: 22,
                      color: short ? AppColors.danger : AppColors.charcoal700),
                ),
              ],
            ),
            const SizedBox(height: 10),
            _spendRow('Wallet balance', Formatters.money(p.walletBalance)),
            _spendRow(
              short ? 'Short by' : 'Left after sending',
              Formatters.money(short ? p.deficit : p.balanceAfter),
              color: short ? AppColors.danger : AppColors.sage600,
              bold: true,
            ),
            if (short) ...[
              const SizedBox(height: 12),
              SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  style: FilledButton.styleFrom(
                      backgroundColor: AppColors.danger),
                  // The Campaigns tab does the actual navigating — see
                  // CampaignOutcome.topUp.
                  onPressed: () =>
                      Navigator.pop(context, CampaignOutcome.topUp),
                  icon: const Icon(Icons.add_card_rounded, size: 18),
                  label: Text('Top up ${Formatters.money(p.deficit)}'),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _spendRow(String label, String value,
          {Color? color, bool bold = false}) =>
      Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Row(
          children: [
            Text(label,
                style: const TextStyle(
                    fontSize: 12.5, color: AppColors.charcoal500)),
            const Spacer(),
            Text(
              value,
              style: TextStyle(
                fontSize: 13,
                fontWeight: bold ? FontWeight.w700 : FontWeight.w600,
                color: color ?? AppColors.charcoal700,
              ),
            ),
          ],
        ),
      );

  /// Every reason the campaign can't go out yet, live. Empty means it's ready.
  Widget _checklist() {
    final blockers = _sendBlockers;
    if (blockers.isEmpty) {
      final p = _preview;
      return Row(
        children: [
          const Icon(Icons.check_circle_rounded,
              size: 16, color: AppColors.sage600),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              p == null
                  ? 'Ready to send.'
                  : 'Ready — ${Formatters.number(p.recipientCount)} '
                      '${p.recipientCount == 1 ? 'customer' : 'customers'} for '
                      '${Formatters.money(p.totalCost)}.',
              style: const TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: AppColors.sage600),
            ),
          ),
        ],
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final blocker in blockers)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Padding(
                  padding: EdgeInsets.only(top: 1),
                  child: Icon(Icons.radio_button_unchecked_rounded,
                      size: 15, color: AppColors.charcoal400),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    blocker,
                    style: const TextStyle(
                        fontSize: 12.5, color: AppColors.charcoal600),
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _footer() {
    final canSaveDraft = _draftBlockers.isEmpty && !_saving;
    final canSend = _sendBlockers.isEmpty && !_saving && !_previewLoading;

    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (_error != null) ...[
            Row(
              children: [
                const Icon(Icons.error_outline_rounded,
                    size: 16, color: AppColors.danger),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(_error!,
                      style: const TextStyle(
                          fontSize: 12.5, color: AppColors.danger)),
                ),
              ],
            ),
            const SizedBox(height: 10),
          ],
          Wrap(
            alignment: WrapAlignment.end,
            spacing: 10,
            runSpacing: 10,
            children: [
              TextButton(
                onPressed: canSaveDraft ? _saveDraft : null,
                child: Text(_isEdit ? 'Save changes' : 'Save draft'),
              ),
              OutlinedButton.icon(
                onPressed: canSend ? _schedule : null,
                icon: const Icon(Icons.schedule_rounded, size: 18),
                label: const Text('Schedule'),
              ),
              FilledButton.icon(
                onPressed: canSend ? _sendNow : null,
                icon: _saving
                    ? const SizedBox(
                        height: 16,
                        width: 16,
                        child: CircularProgressIndicator(
                            strokeWidth: 2.2, color: Colors.white),
                      )
                    : const Icon(Icons.send_rounded, size: 18),
                label: Text(
                  _preview == null || _preview!.recipientCount == 0
                      ? 'Send now'
                      : 'Send now · ${Formatters.money(_preview!.totalCost)}',
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// Picks a message to start from: the store's own saved templates, then the
/// built-in starters.
///
/// This WATCHES smsTemplatesProvider. The old picker called
/// `ref.read(smsTemplatesProvider).valueOrNull` — but nothing in the composer
/// subscribed to that autoDispose provider, so the read kicked off a fetch and
/// returned AsyncLoading (i.e. null) every single time, then disposed it again.
/// "Use template" could therefore only ever say "No saved templates yet", even
/// for a store that had one saved (smoovie's "Daily Menu" was invisible this
/// whole time). Watching subscribes properly, so the fetch resolves and rebuilds.
class _TemplatePickerSheet extends ConsumerWidget {
  const _TemplatePickerSheet();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final saved = ref.watch(smsTemplatesProvider);

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 16, 12, 8),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text('Use a template',
                        style: AppTypography.display(size: 20)),
                    const SizedBox(height: 2),
                    const Text(
                      'Tags like {{name}} fill in per customer when it sends.',
                      style: TextStyle(
                          fontSize: 12.5, color: AppColors.charcoal500),
                    ),
                  ],
                ),
              ),
              IconButton(
                icon: const Icon(Icons.close_rounded),
                onPressed: () => Navigator.pop(context),
              ),
            ],
          ),
        ),
        const Divider(height: 1),
        Flexible(
          child: ListView(
            shrinkWrap: true,
            padding: const EdgeInsets.only(bottom: 16),
            children: [
              _sectionLabel('Your templates'),
              saved.when(
                loading: () => const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                  child: SkeletonLines(lines: 2),
                ),
                error: (_, __) => _note(
                  'Could not load your saved templates.',
                  color: AppColors.danger,
                ),
                data: (list) => list.isEmpty
                    ? _note(
                        'None saved yet. Anything you save on the Templates tab '
                        'shows up here.',
                      )
                    : Column(
                        children: [
                          for (final t in list)
                            _TemplateTile(
                              icon: Icons.sticky_note_2_outlined,
                              name: t.name,
                              content: t.content,
                              onTap: () => Navigator.pop(context, t.content),
                            ),
                        ],
                      ),
              ),
              const SizedBox(height: 8),
              _sectionLabel('Starters'),
              for (final s in kStarterTemplates)
                _TemplateTile(
                  icon: Icons.auto_awesome_outlined,
                  name: s.name,
                  content: s.content,
                  needsCoupon: s.needsCoupon,
                  onTap: () => Navigator.pop(context, s.content),
                ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _sectionLabel(String text) => Padding(
        padding: const EdgeInsets.fromLTRB(20, 14, 20, 6),
        child: Text(
          text.toUpperCase(),
          style: const TextStyle(
            fontSize: 11.5,
            fontWeight: FontWeight.w700,
            color: AppColors.charcoal500,
            letterSpacing: 0.5,
          ),
        ),
      );

  Widget _note(String text, {Color color = AppColors.charcoal500}) => Padding(
        padding: const EdgeInsets.fromLTRB(20, 2, 20, 8),
        child: Text(text, style: TextStyle(fontSize: 12.5, color: color)),
      );
}

class _TemplateTile extends StatelessWidget {
  const _TemplateTile({
    required this.icon,
    required this.name,
    required this.content,
    required this.onTap,
    this.needsCoupon = false,
  });

  final IconData icon;
  final String name;
  final String content;
  final VoidCallback onTap;
  final bool needsCoupon;

  @override
  Widget build(BuildContext context) {
    final parts = calculateSmsParts(content);
    return ListTile(
      onTap: onTap,
      leading: Icon(icon, size: 20, color: AppColors.brand500),
      title: Row(
        children: [
          Flexible(
            child: Text(name,
                style: const TextStyle(fontWeight: FontWeight.w600)),
          ),
          if (needsCoupon) ...[
            const SizedBox(width: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
              decoration: BoxDecoration(
                color: AppColors.warning.withValues(alpha: 0.10),
                borderRadius: BorderRadius.circular(999),
                border:
                    Border.all(color: AppColors.warning.withValues(alpha: 0.4)),
              ),
              child: const Text(
                'needs a coupon',
                style: TextStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w700,
                    color: AppColors.warning),
              ),
            ),
          ],
        ],
      ),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SizedBox(height: 2),
          Text(content,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 12.5)),
          const SizedBox(height: 3),
          Text(
            // Before tags are resolved, so it is the floor, not the final bill —
            // the composer's Spend panel prices the real thing per recipient.
            '~${parts.parts} SMS part${parts.parts == 1 ? '' : 's'} before tags fill in',
            style: const TextStyle(fontSize: 11, color: AppColors.charcoal400),
          ),
        ],
      ),
    );
  }
}

/// Leading icon for an audience chip, keyed off the segment's `type`.
IconData _segmentTypeIcon(String type) => switch (type) {
      'GROUP_BASED' => Icons.folder_outlined,
      'TIER_BASED' => Icons.workspace_premium_outlined,
      'ALL' => Icons.groups_outlined,
      'RULE_BASED' => Icons.filter_alt_outlined,
      'MANUAL' => Icons.touch_app_outlined,
      _ => Icons.people_outline,
    };

/// Picks which order link to insert: the storefront (the `{{order_url}}` merge
/// tag) or one of the store's active private-ordering links (its literal URL).
/// Pops the chosen text, or null if dismissed.
class _OrderLinkPickerSheet extends StatelessWidget {
  const _OrderLinkPickerSheet({required this.links});

  final List<PrivateLink> links;

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 16, 12, 8),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text('Add an order link',
                        style: AppTypography.display(size: 20)),
                    const SizedBox(height: 2),
                    const Text(
                      'Pick which link customers should tap in this message.',
                      style: TextStyle(
                          fontSize: 12.5, color: AppColors.charcoal500),
                    ),
                  ],
                ),
              ),
              IconButton(
                icon: const Icon(Icons.close_rounded),
                onPressed: () => Navigator.pop(context),
              ),
            ],
          ),
        ),
        const Divider(height: 1),
        Flexible(
          child: ListView(
            shrinkWrap: true,
            padding: const EdgeInsets.only(bottom: 16),
            children: [
              ListTile(
                leading: const Icon(Icons.storefront_outlined,
                    color: AppColors.brand500),
                title: const Text('Your online store',
                    style: TextStyle(fontWeight: FontWeight.w600)),
                subtitle: const Text(
                  'Inserts {{order_url}} — your storefront menu, filled in when '
                  'it sends.',
                  style: TextStyle(fontSize: 12.5),
                ),
                onTap: () => Navigator.pop(context, '{{order_url}}'),
              ),
              _sectionLabel('Pre-order links'),
              for (final link in links)
                ListTile(
                  leading:
                      const Icon(Icons.link_rounded, color: AppColors.brand500),
                  title: Text(link.name,
                      style: const TextStyle(fontWeight: FontWeight.w600)),
                  subtitle: Text(link.url,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 12.5)),
                  onTap: () => Navigator.pop(context, link.url),
                ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _sectionLabel(String text) => Padding(
        padding: const EdgeInsets.fromLTRB(20, 14, 20, 6),
        child: Text(
          text.toUpperCase(),
          style: const TextStyle(
            fontSize: 11.5,
            fontWeight: FontWeight.w700,
            color: AppColors.charcoal500,
            letterSpacing: 0.5,
          ),
        ),
      );
}
