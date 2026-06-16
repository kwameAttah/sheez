import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/theme/app_colors.dart';
import '../../../models/branch.dart';
import '../../../models/product.dart';
import '../../inventory/data/inventory_repository.dart';
import '../../pos/data/pos_repository.dart';
import '../data/branches_repository.dart';

/// Move stock of one product from the ACTIVE branch to another branch.
/// PER_BRANCH only (the server rejects it otherwise). Port of
/// `client/src/features/inventory/StockTransferModal.tsx`.
class StockTransferSheet extends ConsumerStatefulWidget {
  const StockTransferSheet({super.key});

  @override
  ConsumerState<StockTransferSheet> createState() => _StockTransferSheetState();
}

class _StockTransferSheetState extends ConsumerState<StockTransferSheet> {
  String? _productId;
  String? _toBranchId;
  final _qty = TextEditingController();
  final _reason = TextEditingController();
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _qty.dispose();
    _reason.dispose();
    super.dispose();
  }

  Future<void> _submit(Branch from) async {
    final qty = double.tryParse(_qty.text.trim()) ?? 0;
    if (_productId == null || _toBranchId == null || qty <= 0) {
      setState(() =>
          _error = 'Pick a product, a destination branch and a quantity.');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await ref.read(inventoryRepositoryProvider).transferStock(
            productId: _productId!,
            fromBranchId: from.id,
            toBranchId: _toBranchId!,
            quantity: qty,
            reason: _reason.text.trim(),
          );
      ref.invalidate(stockLevelsProvider);
      if (mounted) {
        Navigator.pop(context);
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('Stock transferred')));
      }
    } on ApiException catch (e) {
      setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final from = ref.watch(currentBranchProvider);
    final destinations = ref
        .watch(activeBranchesProvider)
        .where((b) => b.id != from?.id)
        .toList();
    final products =
        ref.watch(posProductsProvider).valueOrNull ?? const <Product>[];

    return Padding(
      padding: EdgeInsets.only(
        left: 20,
        right: 20,
        top: 20,
        bottom: MediaQuery.of(context).viewInsets.bottom + 20,
      ),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text('Transfer stock',
                style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
            const SizedBox(height: 4),
            Text('From ${from?.name ?? 'this branch'} → another branch',
                style: const TextStyle(color: AppColors.charcoal500)),
            const SizedBox(height: 16),
            if (_error != null) ...[
              Text(_error!, style: const TextStyle(color: AppColors.danger)),
              const SizedBox(height: 12),
            ],
            _dropdown(
              label: 'Product',
              hint: 'Select product',
              value: _productId,
              items: [
                for (final p in products)
                  DropdownMenuItem(
                      value: p.id,
                      child: Text(p.name, overflow: TextOverflow.ellipsis)),
              ],
              onChanged: (v) => setState(() => _productId = v),
            ),
            const SizedBox(height: 12),
            _dropdown(
              label: 'To branch',
              hint: 'Select destination',
              value: _toBranchId,
              items: [
                for (final b in destinations)
                  DropdownMenuItem(
                      value: b.id, child: Text('${b.name} (${b.code})')),
              ],
              onChanged: (v) => setState(() => _toBranchId = v),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _qty,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: const InputDecoration(labelText: 'Quantity'),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _reason,
              decoration: const InputDecoration(labelText: 'Reason (optional)'),
            ),
            const SizedBox(height: 18),
            SizedBox(
              height: 50,
              child: FilledButton(
                onPressed: (_saving || from == null) ? null : () => _submit(from),
                child: _saving
                    ? const SizedBox(
                        height: 22,
                        width: 22,
                        child: CircularProgressIndicator(
                            strokeWidth: 2.4, color: Colors.white))
                    : const Text('Transfer'),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _dropdown({
    required String label,
    required String hint,
    required String? value,
    required List<DropdownMenuItem<String>> items,
    required ValueChanged<String?> onChanged,
  }) {
    return InputDecorator(
      decoration:
          InputDecoration(labelText: label, border: const OutlineInputBorder()),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<String>(
          isExpanded: true,
          value: value,
          hint: Text(hint),
          items: items,
          onChanged: onChanged,
        ),
      ),
    );
  }
}
