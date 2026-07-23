import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/utils/formatters.dart';
import '../../../models/category.dart';
import '../../../models/coupon.dart';
import '../../../models/customer.dart';
import '../../../models/enums.dart';
import '../../../models/product.dart';
import '../../categories/data/categories_repository.dart';
import '../../customers/data/customers_repository.dart';
import '../../products/data/products_repository.dart';
import '../data/coupons_repository.dart';

/// Full catalogue for the product pickers. A single high-limit fetch — plenty
/// for a food shop's catalogue and far simpler than paging inside a picker.
final couponPickerProductsProvider =
    FutureProvider.autoDispose<List<Product>>((ref) async {
  final page = await ref
      .watch(productsRepositoryProvider)
      .list(const ProductFilters(limit: 500));
  return page.items;
});

/// Opens the create/edit coupon sheet. Pass [existing] to edit.
Future<bool?> showCouponEditor(BuildContext context, {Coupon? existing}) {
  return showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.white,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
    ),
    builder: (_) => CouponEditorSheet(existing: existing),
  );
}

class CouponEditorSheet extends ConsumerStatefulWidget {
  const CouponEditorSheet({super.key, this.existing});
  final Coupon? existing;

  @override
  ConsumerState<CouponEditorSheet> createState() => _CouponEditorSheetState();
}

class _CouponEditorSheetState extends ConsumerState<CouponEditorSheet> {
  // Sentinel value for a fully-free delivery coupon: any real delivery fee is
  // smaller, so the server's min(value, fee) always waives the whole fee.
  static const double _freeDeliverySentinel = 1000000;

  final _code = TextEditingController();
  final _name = TextEditingController();
  final _description = TextEditingController();
  final _value = TextEditingController();
  final _freeItemQty = TextEditingController(text: '1');
  final _maxDiscountCap = TextEditingController();
  final _maxRedemptions = TextEditingController();
  final _maxPerCustomer = TextEditingController();
  final _minSpend = TextEditingController();
  final _minQuantity = TextEditingController();

  CouponType _type = CouponType.percentage;
  CouponAppliesTo _appliesTo = CouponAppliesTo.orderItems;
  CouponChannel _channel = CouponChannel.all;
  CouponAudienceType _audience = CouponAudienceType.all;
  DateTime _startDate = DateTime.now();
  DateTime? _endDate;
  bool _stackable = false;

  String? _freeItemProductId;
  String? _freeItemProductName;

  final Set<String> _eligibleProducts = {};
  final Set<String> _excludedProducts = {};
  final Set<String> _eligibleCategories = {};
  final Set<String> _excludedCategories = {};
  final Set<String> _audienceTiers = {};
  // id -> name, so already-chosen customers render as chips without a re-fetch.
  final Map<String, String> _audienceCustomers = {};

  bool _saving = false;
  String? _error;

  bool get _isEdit => widget.existing != null;

  @override
  void initState() {
    super.initState();
    final c = widget.existing;
    if (c == null) return;
    _code.text = c.code;
    _name.text = c.name;
    _description.text = c.description ?? '';
    _type = c.type;
    _value.text = _type == CouponType.deliveryFee || _type == CouponType.freeItem
        ? ''
        : _trimNum(c.value);
    _appliesTo = c.appliesTo;
    _channel = c.channel;
    _audience = c.audienceType;
    _startDate = c.startDate;
    _endDate = c.endDate;
    _stackable = c.isStackable;
    _freeItemProductId = c.freeItemProductId;
    _freeItemProductName = c.freeItemProduct?.name;
    _freeItemQty.text = '${c.freeItemQuantity}';
    if (c.maxDiscountCap != null) _maxDiscountCap.text = _trimNum(c.maxDiscountCap!);
    if (c.maxRedemptions != null) _maxRedemptions.text = '${c.maxRedemptions}';
    if (c.maxPerCustomer != null) _maxPerCustomer.text = '${c.maxPerCustomer}';
    if (c.minSpend != null) _minSpend.text = _trimNum(c.minSpend!);
    if (c.minQuantity != null) _minQuantity.text = '${c.minQuantity}';
    _eligibleProducts.addAll(c.eligibleProductIds);
    _excludedProducts.addAll(c.excludedProductIds);
    _eligibleCategories.addAll(c.eligibleCategoryIds);
    _excludedCategories.addAll(c.excludedCategoryIds);
    _audienceTiers.addAll(c.audienceTierIds);
    for (final id in c.audienceCustomerIds) {
      _audienceCustomers[id] = id; // name resolves when the picker is opened
    }
  }

  @override
  void dispose() {
    for (final c in [
      _code, _name, _description, _value, _freeItemQty, _maxDiscountCap,
      _maxRedemptions, _maxPerCustomer, _minSpend, _minQuantity,
    ]) {
      c.dispose();
    }
    super.dispose();
  }

  static String _trimNum(double v) =>
      v == v.roundToDouble() ? v.toStringAsFixed(0) : v.toString();

  bool get _needsValue =>
      _type == CouponType.percentage || _type == CouponType.fixedAmount;

  bool get _showsAppliesTo => _needsValue; // only %/amount choose where it lands

  // ─────────────────────── save ───────────────────────

  Future<void> _save() async {
    final code = _code.text.trim().toUpperCase();
    if (!_isEdit && code.isEmpty) {
      setState(() => _error = 'Code is required.');
      return;
    }
    if (_name.text.trim().isEmpty) {
      setState(() => _error = 'Name is required.');
      return;
    }
    if (_needsValue && (double.tryParse(_value.text.trim()) ?? 0) <= 0) {
      setState(() => _error = 'Enter a discount value greater than 0.');
      return;
    }
    if (_type == CouponType.freeItem && _freeItemProductId == null) {
      setState(() => _error = 'Pick the free product.');
      return;
    }
    if (_endDate != null && _endDate!.isBefore(_startDate)) {
      setState(() => _error = 'End date must be after the start date.');
      return;
    }

    setState(() {
      _saving = true;
      _error = null;
    });

    // Delivery-fee is forced when the reward IS "free delivery"; a %/amount
    // reward uses whatever the admin picked.
    final appliesTo =
        _type == CouponType.deliveryFee ? CouponAppliesTo.deliveryFee : _appliesTo;

    final double value = switch (_type) {
      CouponType.deliveryFee => _freeDeliverySentinel,
      CouponType.freeItem => 0,
      _ => double.tryParse(_value.text.trim()) ?? 0,
    };

    final body = <String, dynamic>{
      'name': _name.text.trim(),
      'type': _type.wire,
      'value': value,
      'description': _description.text.trim(),
      'startDate': _startDate.toIso8601String(),
      'appliesTo': appliesTo.wire,
      'channel': _channel.wire,
      'audienceType': _audience.wire,
      'isStackable': _stackable,
      'eligibleProductIds': _eligibleProducts.toList(),
      'excludedProductIds': _excludedProducts.toList(),
      'eligibleCategoryIds': _eligibleCategories.toList(),
      'excludedCategoryIds': _excludedCategories.toList(),
      'audienceCustomerIds':
          _audience == CouponAudienceType.customers ? _audienceCustomers.keys.toList() : <String>[],
      'audienceTierIds':
          _audience == CouponAudienceType.tiers ? _audienceTiers.toList() : <String>[],
    };
    if (!_isEdit) body['code'] = code;

    // Nullable scalars: send the value when set; on edit send null to clear;
    // on create omit (the create schema rejects null for these).
    void scalar(String key, Object? v) {
      if (v != null) {
        body[key] = v;
      } else if (_isEdit) {
        body[key] = null;
      }
    }

    scalar('endDate', _endDate?.toIso8601String());
    scalar('maxDiscountCap',
        _type == CouponType.percentage ? _parseDouble(_maxDiscountCap) : null);
    scalar('maxRedemptions', _parseInt(_maxRedemptions));
    scalar('maxPerCustomer', _parseInt(_maxPerCustomer));
    scalar('minSpend', _parseDouble(_minSpend));
    scalar('minQuantity', _parseInt(_minQuantity));

    if (_type == CouponType.freeItem) {
      body['freeItemProductId'] = _freeItemProductId;
      body['freeItemQuantity'] = int.tryParse(_freeItemQty.text.trim()) ?? 1;
    } else if (_isEdit) {
      body['freeItemProductId'] = null; // clear a previous free item
    }

    try {
      final repo = ref.read(couponsRepositoryProvider);
      if (_isEdit) {
        await repo.update(widget.existing!.id, body);
      } else {
        await repo.create(body);
      }
      ref.invalidate(couponsListProvider);
      if (mounted) Navigator.pop(context, true);
    } on ApiException catch (e) {
      setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  static double? _parseDouble(TextEditingController c) {
    final t = c.text.trim();
    if (t.isEmpty) return null;
    return double.tryParse(t);
  }

  static int? _parseInt(TextEditingController c) {
    final t = c.text.trim();
    if (t.isEmpty) return null;
    return int.tryParse(t);
  }

  // ─────────────────────── build ───────────────────────

  @override
  Widget build(BuildContext context) {
    final height = MediaQuery.of(context).size.height * 0.92;
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
      child: SizedBox(
        height: height,
        child: Column(
          children: [
            const SizedBox(height: 10),
            Container(
              width: 40,
              height: 4,
              decoration: BoxDecoration(
                color: AppColors.cream100,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 8),
              child: Row(
                children: [
                  Expanded(
                    child: Text(_isEdit ? 'Edit coupon' : 'New coupon',
                        style: AppTypography.display(size: 22)),
                  ),
                  IconButton(
                    onPressed: () => Navigator.pop(context),
                    icon: const Icon(Icons.close_rounded),
                  ),
                ],
              ),
            ),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(20, 4, 20, 24),
                children: [
                  if (_error != null) ...[
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: AppColors.danger.withValues(alpha: 0.08),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Text(_error!,
                          style: const TextStyle(color: AppColors.danger)),
                    ),
                    const SizedBox(height: 14),
                  ],
                  _basicsSection(),
                  _rewardSection(),
                  _scopeSection(),
                  _audienceSection(),
                  _scheduleSection(),
                  _limitsSection(),
                  _channelSection(),
                ],
              ),
            ),
            SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
                child: SizedBox(
                  height: 52,
                  child: FilledButton(
                    onPressed: _saving ? null : _save,
                    child: _saving
                        ? const SizedBox(
                            height: 22,
                            width: 22,
                            child: CircularProgressIndicator(
                                strokeWidth: 2.4, color: Colors.white))
                        : Text(_isEdit ? 'Save changes' : 'Create coupon'),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ── sections ──

  Widget _sectionHeader(String title, {String? hint}) => Padding(
        padding: const EdgeInsets.only(top: 22, bottom: 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title.toUpperCase(),
                style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.6,
                    color: AppColors.charcoal500)),
            if (hint != null) ...[
              const SizedBox(height: 3),
              Text(hint,
                  style: const TextStyle(
                      fontSize: 12, color: AppColors.charcoal400)),
            ],
          ],
        ),
      );

  Widget _basicsSection() => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            controller: _code,
            enabled: !_isEdit,
            textCapitalization: TextCapitalization.characters,
            inputFormatters: [
              FilteringTextInputFormatter.deny(RegExp(r'\s')),
            ],
            decoration: InputDecoration(
              labelText: 'Code (e.g. SAVE10)',
              helperText: _isEdit ? 'Code cannot be changed' : null,
            ),
          ),
          const SizedBox(height: 14),
          TextField(
            controller: _name,
            decoration: const InputDecoration(labelText: 'Name'),
          ),
          const SizedBox(height: 14),
          TextField(
            controller: _description,
            maxLines: 2,
            minLines: 1,
            decoration:
                const InputDecoration(labelText: 'Description (optional)'),
          ),
        ],
      );

  Widget _rewardSection() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _sectionHeader('Reward'),
        InputDecorator(
          decoration: const InputDecoration(labelText: 'Type'),
          child: DropdownButtonHideUnderline(
            child: DropdownButton<CouponType>(
              isExpanded: true,
              value: _type,
              items: [
                for (final t in CouponType.values)
                  DropdownMenuItem(value: t, child: Text(t.label)),
              ],
              onChanged: (v) => setState(() => _type = v ?? _type),
            ),
          ),
        ),
        if (_needsValue) ...[
          const SizedBox(height: 14),
          TextField(
            controller: _value,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: InputDecoration(
              labelText: _type == CouponType.percentage
                  ? 'Percentage off'
                  : 'Amount off',
              suffixText: _type == CouponType.percentage ? '%' : null,
              prefixText: _type == CouponType.fixedAmount ? '₵ ' : null,
            ),
          ),
        ],
        if (_type == CouponType.deliveryFee) ...[
          const SizedBox(height: 10),
          _infoNote('Waives the full delivery fee. For a partial delivery '
              'discount, use a percentage/amount reward and set "Applies to" to '
              'Delivery fee.'),
        ],
        if (_type == CouponType.freeItem) ...[
          const SizedBox(height: 14),
          _freeItemPicker(),
          const SizedBox(height: 14),
          TextField(
            controller: _freeItemQty,
            keyboardType: TextInputType.number,
            decoration: const InputDecoration(labelText: 'Free quantity'),
          ),
        ],
        if (_showsAppliesTo) ...[
          const SizedBox(height: 16),
          const Text('Applies to',
              style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: AppColors.charcoal500)),
          const SizedBox(height: 8),
          _segmented<CouponAppliesTo>(
            value: _appliesTo,
            options: const [
              (CouponAppliesTo.orderItems, 'Items'),
              (CouponAppliesTo.deliveryFee, 'Delivery'),
              (CouponAppliesTo.entireOrder, 'Whole order'),
            ],
            onChanged: (v) => setState(() => _appliesTo = v),
          ),
          if (_appliesTo == CouponAppliesTo.orderItems &&
              (_eligibleProducts.isNotEmpty || _eligibleCategories.isNotEmpty))
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: _infoNote(
                  'Discount applies to the eligible items only (see scope below).'),
            ),
        ],
      ],
    );
  }

  Widget _freeItemPicker() {
    final products = ref.watch(couponPickerProductsProvider);
    final label = _freeItemProductName ?? 'Select product';
    return InkWell(
      onTap: () async {
        final list = products.valueOrNull ?? const <Product>[];
        final picked = await _pickSingleProduct(list);
        if (picked != null) {
          setState(() {
            _freeItemProductId = picked.id;
            _freeItemProductName = picked.name;
          });
        }
      },
      borderRadius: BorderRadius.circular(12),
      child: InputDecorator(
        decoration: const InputDecoration(labelText: 'Free product'),
        child: Row(
          children: [
            Expanded(
                child: Text(label,
                    style: TextStyle(
                        color: _freeItemProductId == null
                            ? AppColors.charcoal400
                            : AppColors.charcoal900))),
            const Icon(Icons.chevron_right_rounded, color: AppColors.charcoal400),
          ],
        ),
      ),
    );
  }

  Widget _scopeSection() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _sectionHeader('Product & category scope',
            hint:
                'Limit the coupon to specific products or categories. The coupon '
                'only applies when the cart contains them; for an item discount, '
                'only those items are discounted.'),
        _pickerRow(
          label: 'Eligible products',
          count: _eligibleProducts.length,
          onTap: () => _editProductSet(_eligibleProducts, 'Eligible products'),
        ),
        _pickerRow(
          label: 'Eligible categories',
          count: _eligibleCategories.length,
          onTap: () =>
              _editCategorySet(_eligibleCategories, 'Eligible categories'),
        ),
        const SizedBox(height: 6),
        _pickerRow(
          label: 'Excluded products',
          count: _excludedProducts.length,
          onTap: () => _editProductSet(_excludedProducts, 'Excluded products'),
        ),
        _pickerRow(
          label: 'Excluded categories',
          count: _excludedCategories.length,
          onTap: () =>
              _editCategorySet(_excludedCategories, 'Excluded categories'),
        ),
      ],
    );
  }

  Widget _audienceSection() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _sectionHeader('Who can use it'),
        _segmented<CouponAudienceType>(
          value: _audience,
          options: const [
            (CouponAudienceType.all, 'Everyone'),
            (CouponAudienceType.customers, 'Customers'),
            (CouponAudienceType.tiers, 'Tiers'),
          ],
          onChanged: (v) => setState(() => _audience = v),
        ),
        if (_audience == CouponAudienceType.customers) ...[
          const SizedBox(height: 10),
          _pickerRow(
            label: 'Selected customers',
            count: _audienceCustomers.length,
            onTap: _editCustomers,
          ),
        ],
        if (_audience == CouponAudienceType.tiers) ...[
          const SizedBox(height: 10),
          _tierChips(),
        ],
      ],
    );
  }

  Widget _scheduleSection() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _sectionHeader('Schedule'),
        Row(
          children: [
            Expanded(
              child: _dateField(
                label: 'Starts',
                value: _startDate,
                onTap: () async {
                  final d = await _pickDate(_startDate);
                  if (d != null) setState(() => _startDate = d);
                },
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: _dateField(
                label: 'Ends (optional)',
                value: _endDate,
                onClear: _endDate == null ? null : () => setState(() => _endDate = null),
                onTap: () async {
                  final d = await _pickDate(_endDate ?? _startDate);
                  if (d != null) setState(() => _endDate = d);
                },
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _limitsSection() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _sectionHeader('Limits (optional)'),
        Row(
          children: [
            Expanded(
              child: TextField(
                controller: _maxRedemptions,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(labelText: 'Total uses'),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: TextField(
                controller: _maxPerCustomer,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(labelText: 'Per customer'),
              ),
            ),
          ],
        ),
        const SizedBox(height: 14),
        Row(
          children: [
            Expanded(
              child: TextField(
                controller: _minSpend,
                keyboardType:
                    const TextInputType.numberWithOptions(decimal: true),
                decoration: const InputDecoration(
                    labelText: 'Min spend', prefixText: '₵ '),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: TextField(
                controller: _minQuantity,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(labelText: 'Min items'),
              ),
            ),
          ],
        ),
        if (_type == CouponType.percentage) ...[
          const SizedBox(height: 14),
          TextField(
            controller: _maxDiscountCap,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: const InputDecoration(
                labelText: 'Max discount (cap)', prefixText: '₵ '),
          ),
        ],
      ],
    );
  }

  Widget _channelSection() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _sectionHeader('Channel'),
        _segmented<CouponChannel>(
          value: _channel,
          options: const [
            (CouponChannel.all, 'POS & Online'),
            (CouponChannel.pos, 'POS'),
            (CouponChannel.online, 'Online'),
          ],
          onChanged: (v) => setState(() => _channel = v),
        ),
        const SizedBox(height: 6),
        SwitchListTile.adaptive(
          contentPadding: EdgeInsets.zero,
          value: _stackable,
          onChanged: (v) => setState(() => _stackable = v),
          title: const Text('Stackable',
              style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
          subtitle: const Text('Allow together with a manual discount',
              style: TextStyle(fontSize: 12, color: AppColors.charcoal400)),
        ),
      ],
    );
  }

  // ── small building blocks ──

  Widget _infoNote(String text) => Container(
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: AppColors.cream100.withValues(alpha: 0.5),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Icon(Icons.info_outline_rounded,
                size: 16, color: AppColors.charcoal400),
            const SizedBox(width: 8),
            Expanded(
              child: Text(text,
                  style: const TextStyle(
                      fontSize: 12, color: AppColors.charcoal500)),
            ),
          ],
        ),
      );

  Widget _pickerRow(
      {required String label, required int count, required VoidCallback onTap}) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(10),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 10),
        child: Row(
          children: [
            Expanded(
                child: Text(label, style: const TextStyle(fontSize: 14))),
            Text(
              count == 0 ? 'Any' : '$count selected',
              style: TextStyle(
                  fontSize: 13,
                  color: count == 0
                      ? AppColors.charcoal400
                      : AppColors.brand600,
                  fontWeight: count == 0 ? FontWeight.w400 : FontWeight.w600),
            ),
            const Icon(Icons.chevron_right_rounded,
                color: AppColors.charcoal400),
          ],
        ),
      ),
    );
  }

  Widget _segmented<T>({
    required T value,
    required List<(T, String)> options,
    required ValueChanged<T> onChanged,
  }) {
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        for (final (opt, label) in options)
          ChoiceChip(
            label: Text(label),
            selected: value == opt,
            onSelected: (_) => onChanged(opt),
          ),
      ],
    );
  }

  Widget _tierChips() {
    final tiers = ref.watch(customerTiersProvider);
    return tiers.when(
      loading: () => const Padding(
          padding: EdgeInsets.symmetric(vertical: 8),
          child: LinearProgressIndicator()),
      error: (_, __) => const Text('Could not load tiers.',
          style: TextStyle(color: AppColors.danger)),
      data: (list) {
        if (list.isEmpty) {
          return _infoNote('No customer tiers yet.');
        }
        return Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final t in list)
              FilterChip(
                label: Text(t.name),
                selected: _audienceTiers.contains(t.id),
                onSelected: (sel) => setState(() {
                  if (sel) {
                    _audienceTiers.add(t.id);
                  } else {
                    _audienceTiers.remove(t.id);
                  }
                }),
              ),
          ],
        );
      },
    );
  }

  Widget _dateField({
    required String label,
    required DateTime? value,
    required VoidCallback onTap,
    VoidCallback? onClear,
  }) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: InputDecorator(
        decoration: InputDecoration(
          labelText: label,
          suffixIcon: onClear != null
              ? IconButton(
                  icon: const Icon(Icons.clear, size: 18), onPressed: onClear)
              : const Icon(Icons.calendar_today_rounded, size: 16),
        ),
        child: Text(
          value == null ? '—' : Formatters.date(value),
          style: TextStyle(
              color: value == null
                  ? AppColors.charcoal400
                  : AppColors.charcoal900),
        ),
      ),
    );
  }

  Future<DateTime?> _pickDate(DateTime initial) {
    final now = DateTime.now();
    final first = DateTime(now.year - 1);
    return showDatePicker(
      context: context,
      initialDate: initial.isBefore(first) ? now : initial,
      firstDate: first,
      lastDate: now.add(const Duration(days: 365 * 3)),
    );
  }

  // ── picker flows ──

  Future<void> _editProductSet(Set<String> target, String title) async {
    final products = await _ensureProducts();
    if (products == null) return;
    final result = await _showMultiSelect(
      title: title,
      options: [
        for (final p in products)
          (id: p.id, label: p.name, subtitle: Formatters.money(p.sellingPrice)),
      ],
      initial: target,
    );
    if (result != null) {
      setState(() {
        target
          ..clear()
          ..addAll(result);
      });
    }
  }

  Future<void> _editCategorySet(Set<String> target, String title) async {
    final cats = await _ensureCategories();
    if (cats == null) return;
    final result = await _showMultiSelect(
      title: title,
      options: [for (final c in cats) (id: c.id, label: c.name, subtitle: null)],
      initial: target,
    );
    if (result != null) {
      setState(() {
        target
          ..clear()
          ..addAll(result);
      });
    }
  }

  Future<Product?> _pickSingleProduct(List<Product> products) async {
    final result = await _showMultiSelect(
      title: 'Free product',
      single: true,
      options: [
        for (final p in products)
          (id: p.id, label: p.name, subtitle: Formatters.money(p.sellingPrice)),
      ],
      initial: _freeItemProductId == null ? {} : {_freeItemProductId!},
    );
    if (result == null || result.isEmpty) return null;
    final id = result.first;
    for (final p in products) {
      if (p.id == id) return p;
    }
    return null;
  }

  Future<List<Product>?> _ensureProducts() async {
    final async = ref.read(couponPickerProductsProvider);
    if (async.hasValue) return async.value;
    try {
      return await ref.read(couponPickerProductsProvider.future);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Could not load products.')));
      }
      return null;
    }
  }

  Future<List<Category>?> _ensureCategories() async {
    final async = ref.read(categoriesListProvider);
    if (async.hasValue) return async.value;
    try {
      return await ref.read(categoriesListProvider.future);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Could not load categories.')));
      }
      return null;
    }
  }

  Future<void> _editCustomers() async {
    final result = await showModalBottomSheet<Map<String, String>>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (_) =>
          _CustomerPickerSheet(initial: Map.of(_audienceCustomers)),
    );
    if (result != null) {
      setState(() {
        _audienceCustomers
          ..clear()
          ..addAll(result);
      });
    }
  }

  /// Generic in-memory multi (or single) select sheet.
  Future<Set<String>?> _showMultiSelect({
    required String title,
    required List<({String id, String label, String? subtitle})> options,
    required Set<String> initial,
    bool single = false,
  }) {
    return showModalBottomSheet<Set<String>>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (_) => _MultiSelectSheet(
          title: title, options: options, initial: initial, single: single),
    );
  }
}

// ─────────────────────── multi-select sheet ───────────────────────

class _MultiSelectSheet extends StatefulWidget {
  const _MultiSelectSheet({
    required this.title,
    required this.options,
    required this.initial,
    this.single = false,
  });

  final String title;
  final List<({String id, String label, String? subtitle})> options;
  final Set<String> initial;
  final bool single;

  @override
  State<_MultiSelectSheet> createState() => _MultiSelectSheetState();
}

class _MultiSelectSheetState extends State<_MultiSelectSheet> {
  late final Set<String> _selected = {...widget.initial};
  String _query = '';

  @override
  Widget build(BuildContext context) {
    final q = _query.trim().toLowerCase();
    final filtered = q.isEmpty
        ? widget.options
        : widget.options
            .where((o) => o.label.toLowerCase().contains(q))
            .toList();
    final height = MediaQuery.of(context).size.height * 0.8;
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
      child: SizedBox(
        height: height,
        child: Column(
          children: [
            const SizedBox(height: 12),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 12, 4),
              child: Row(
                children: [
                  Expanded(
                      child: Text(widget.title,
                          style: AppTypography.display(size: 18))),
                  if (!widget.single)
                    Text('${_selected.length} selected',
                        style: const TextStyle(
                            fontSize: 12, color: AppColors.charcoal400)),
                  IconButton(
                    onPressed: () => Navigator.pop(context, _selected),
                    icon: const Icon(Icons.check_rounded,
                        color: AppColors.brand600),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
              child: TextField(
                autofocus: true,
                onChanged: (v) => setState(() => _query = v),
                decoration: const InputDecoration(
                  hintText: 'Search…',
                  prefixIcon: Icon(Icons.search_rounded),
                  isDense: true,
                ),
              ),
            ),
            Expanded(
              child: filtered.isEmpty
                  ? const Center(
                      child: Text('No matches',
                          style: TextStyle(color: AppColors.charcoal400)))
                  : ListView.builder(
                      itemCount: filtered.length,
                      itemBuilder: (_, i) {
                        final o = filtered[i];
                        final on = _selected.contains(o.id);
                        return CheckboxListTile(
                          value: on,
                          dense: true,
                          controlAffinity: ListTileControlAffinity.leading,
                          title: Text(o.label),
                          subtitle: o.subtitle == null
                              ? null
                              : Text(o.subtitle!),
                          onChanged: (_) => setState(() {
                            if (widget.single) {
                              _selected
                                ..clear()
                                ..add(o.id);
                              Navigator.pop(context, _selected);
                              return;
                            }
                            if (on) {
                              _selected.remove(o.id);
                            } else {
                              _selected.add(o.id);
                            }
                          }),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

// ─────────────────────── customer picker (server search) ───────────────────────

class _CustomerPickerSheet extends ConsumerStatefulWidget {
  const _CustomerPickerSheet({required this.initial});
  final Map<String, String> initial;

  @override
  ConsumerState<_CustomerPickerSheet> createState() =>
      _CustomerPickerSheetState();
}

class _CustomerPickerSheetState extends ConsumerState<_CustomerPickerSheet> {
  late final Map<String, String> _selected = {...widget.initial};
  final _search = TextEditingController();
  Timer? _debounce;
  String _query = '';
  Future<List<Customer>>? _future;

  @override
  void initState() {
    super.initState();
    _future = _fetch('');
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _search.dispose();
    super.dispose();
  }

  Future<List<Customer>> _fetch(String q) async {
    final page = await ref
        .read(customersRepositoryProvider)
        .list(search: q, period: CustomerPeriod.all, page: 1);
    return page.items;
  }

  void _onSearch(String v) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 300), () {
      setState(() {
        _query = v;
        _future = _fetch(v.trim());
      });
    });
  }

  @override
  Widget build(BuildContext context) {
    final height = MediaQuery.of(context).size.height * 0.85;
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
      child: SizedBox(
        height: height,
        child: Column(
          children: [
            const SizedBox(height: 12),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 12, 4),
              child: Row(
                children: [
                  Expanded(
                      child: Text('Select customers',
                          style: AppTypography.display(size: 18))),
                  Text('${_selected.length} selected',
                      style: const TextStyle(
                          fontSize: 12, color: AppColors.charcoal400)),
                  IconButton(
                    onPressed: () => Navigator.pop(context, _selected),
                    icon: const Icon(Icons.check_rounded,
                        color: AppColors.brand600),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
              child: TextField(
                controller: _search,
                autofocus: true,
                onChanged: _onSearch,
                decoration: const InputDecoration(
                  hintText: 'Search by name or phone…',
                  prefixIcon: Icon(Icons.search_rounded),
                  isDense: true,
                ),
              ),
            ),
            if (_selected.isNotEmpty)
              Align(
                alignment: Alignment.centerLeft,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 4),
                  child: Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final e in _selected.entries)
                        InputChip(
                          label: Text(e.value),
                          onDeleted: () =>
                              setState(() => _selected.remove(e.key)),
                        ),
                    ],
                  ),
                ),
              ),
            Expanded(
              child: FutureBuilder<List<Customer>>(
                future: _future,
                builder: (context, snap) {
                  if (snap.connectionState == ConnectionState.waiting) {
                    return const Center(child: CircularProgressIndicator());
                  }
                  if (snap.hasError) {
                    return const Center(
                        child: Text('Could not load customers.',
                            style: TextStyle(color: AppColors.danger)));
                  }
                  final list = snap.data ?? const <Customer>[];
                  if (list.isEmpty) {
                    return Center(
                        child: Text(_query.isEmpty ? 'No customers' : 'No matches',
                            style: const TextStyle(color: AppColors.charcoal400)));
                  }
                  return ListView.builder(
                    itemCount: list.length,
                    itemBuilder: (_, i) {
                      final cust = list[i];
                      final on = _selected.containsKey(cust.id);
                      return CheckboxListTile(
                        value: on,
                        dense: true,
                        controlAffinity: ListTileControlAffinity.leading,
                        title: Text(cust.name),
                        subtitle: Text(cust.phone),
                        onChanged: (_) => setState(() {
                          if (on) {
                            _selected.remove(cust.id);
                          } else {
                            _selected[cust.id] = cust.name;
                          }
                        }),
                      );
                    },
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}
