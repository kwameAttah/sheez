import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:printing/printing.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/widgets/app_card.dart';
import '../../../core/widgets/async_value_view.dart';
import '../../../models/receipt_config.dart';
import '../../../models/sale.dart';
import '../../../models/store_settings.dart';
import '../../pos/presentation/receipt_document.dart';
import '../../pos/presentation/receipt_html.dart';
import '../data/settings_repository.dart';
// On web `PdfPreview` can't raster without pdf.js, so the preview is rendered
// from the same receipt HTML the app prints (native keeps `PdfPreview`).
import '../../pos/presentation/receipt_preview_stub.dart'
    if (dart.library.js_interop) '../../pos/presentation/receipt_preview_web.dart';
import 'pos_branch_scope.dart';
import 'settings_shell.dart';

/// Sample sale used to render the live preview.
final _sampleSale = Sale.fromJson({
  'id': 'preview',
  'receiptNumber': 'RCP-20260603-0042',
  'subtotal': 47.5,
  'discount': 2.5,
  'tax': 3.6,
  'total': 48.6,
  'paymentMethod': 'CASH',
  'paymentStatus': 'COMPLETED',
  'amountPaid': 50,
  'change': 1.4,
  'isVoided': false,
  'orderType': 'TAKE_AWAY',
  'kitchenStatus': 'NEW',
  'userId': 'u1',
  'user': {'id': 'u1', 'name': 'Ama'},
  'couponDiscount': 0,
  'customer': {'id': 'c1', 'name': 'Kwame Mensah', 'phone': '024 555 0101'},
  'createdAt': '2026-06-03T13:24:00.000Z',
  'items': [
    {
      'id': 'i1',
      'quantity': 2,
      'unitPrice': 12.5,
      'total': 25,
      'productId': 'p1',
      'productName': 'Jollof + Chicken',
      'productSku': 'JLF-CHK',
      'modifiers': [
        {'groupName': 'Spice', 'modifierName': 'Extra hot', 'priceAdjustment': 0}
      ],
    },
    {
      'id': 'i2',
      'quantity': 1,
      'unitPrice': 15,
      'total': 15,
      'productId': 'p2',
      'productName': 'Beef Burger',
      'productSku': 'BRG-BEF'
    },
    {
      'id': 'i3',
      'quantity': 1,
      'unitPrice': 7.5,
      'total': 7.5,
      'productId': 'p3',
      'productName': 'Bottled Water',
      'productSku': 'WTR-50'
    },
  ],
});

String _shortCopyLabel(ReceiptCopy c) => switch (c) {
      ReceiptCopy.customer => 'Customer',
      ReceiptCopy.cashier => 'Cashier',
      ReceiptCopy.kitchen => 'Kitchen',
    };

String _copyHint(ReceiptCopy c) => switch (c) {
      ReceiptCopy.customer => "Handed to the customer.",
      ReceiptCopy.cashier => "The shop's own record of the sale.",
      ReceiptCopy.kitchen => 'Prep ticket for the kitchen — no prices.',
    };

class ReceiptSettingsPage extends ConsumerWidget {
  const ReceiptSettingsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(storeSettingsProvider);
    return Scaffold(
      appBar: settingsAppBar('Receipts'),
      body: AsyncValueView<StoreSettings>(
        value: settings,
        onRetry: () => ref.invalidate(storeSettingsProvider),
        // A store with branches chooses who the layouts are for: every branch
        // or the active one (pos_branch_scope.dart).
        data: (s) => PosScopedSettings(
          settings: s,
          builder: (editing, scope) =>
              _ReceiptEditor(settings: editing, scope: scope),
        ),
      ),
    );
  }
}

class _ReceiptEditor extends ConsumerStatefulWidget {
  const _ReceiptEditor({required this.settings, required this.scope});
  final StoreSettings settings;
  final PosSettingsScope? scope;

  @override
  ConsumerState<_ReceiptEditor> createState() => _ReceiptEditorState();
}

class _ReceiptEditorState extends ConsumerState<_ReceiptEditor> {
  late ReceiptTemplates _templates = widget.settings.receiptTemplates.isEmpty
      ? ReceiptTemplates.defaults
      : widget.settings.receiptTemplates;
  ReceiptCopy _copy = ReceiptCopy.customer;
  bool _saving = false;

  ReceiptConfig get _cfg => _templates.forCopy(_copy);

  void _update(ReceiptConfig cfg) {
    setState(() => _templates = _templates.withCopy(_copy, cfg));
    // Unsaved: the branch choice will not switch away and lose it.
    settingsUnsavedChanges.value = true;
  }

  @override
  void dispose() {
    settingsUnsavedChanges.value = false;
    super.dispose();
  }

  Future<void> _save() async {
    setState(() => _saving = true);
    try {
      await persistPosSettings(
          ref, widget.scope, {'receiptTemplates': _templates.toJson()});
      settingsUnsavedChanges.value = false;
      ref.invalidate(storeSettingsProvider);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Receipt layouts saved.')));
      }
    } on ApiException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(e.message)));
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  void _reorder(int oldIndex, int newIndex) {
    final list = [..._cfg.sections];
    if (newIndex > oldIndex) newIndex -= 1;
    final item = list.removeAt(oldIndex);
    list.insert(newIndex, item);
    _update(_cfg.copyWith(sections: list));
  }

  void _toggleSection(int index, bool enabled) {
    final list = [..._cfg.sections];
    list[index] = list[index].copyWith(enabled: enabled);
    _update(_cfg.copyWith(sections: list));
  }

  @override
  Widget build(BuildContext context) {
    final preview = _Preview(
      settings: widget.settings,
      config: _cfg,
      signature: '${_copy.wire}:${_cfg.toJson()}',
    );

    return Column(
      children: [
        // Copy selector — Customer / Cashier / Kitchen.
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
          child: SegmentedButton<ReceiptCopy>(
            segments: [
              for (final c in ReceiptCopy.values)
                ButtonSegment(value: c, label: Text(_shortCopyLabel(c))),
            ],
            selected: {_copy},
            onSelectionChanged: (s) => setState(() => _copy = s.first),
          ),
        ),
        Expanded(
          child: LayoutBuilder(
            builder: (context, c) {
              final wide = c.maxWidth >= 880;
              if (wide) {
                return Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(flex: 3, child: _controls()),
                    const VerticalDivider(width: 1),
                    Expanded(
                      flex: 2,
                      child: Container(
                          color: AppColors.cream100, child: preview),
                    ),
                  ],
                );
              }
              return Column(
                children: [
                  Container(
                      height: 260, color: AppColors.cream100, child: preview),
                  const Divider(height: 1),
                  Expanded(child: _controls()),
                ],
              );
            },
          ),
        ),
        SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: SizedBox(
              height: 50,
              width: double.infinity,
              child: FilledButton.icon(
                onPressed: _saving ? null : _save,
                icon: _saving
                    ? const SizedBox(
                        height: 20,
                        width: 20,
                        child: CircularProgressIndicator(
                            strokeWidth: 2.4, color: Colors.white))
                    : const Icon(Icons.save_rounded),
                label: const Text('Save all receipt layouts'),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _controls() {
    final cfg = _cfg;
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        if (widget.scope != null) ...[
          PosBranchScopeCard(scope: widget.scope),
          const SizedBox(height: 16),
        ],
        AppCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text('Print the ${_shortCopyLabel(_copy)} copy'),
                subtitle: Text(_copyHint(_copy)),
                value: cfg.enabled,
                activeThumbColor: AppColors.brand500,
                onChanged: (v) => _update(cfg.copyWith(enabled: v)),
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        AppCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Printer & paper', style: AppTypography.display(size: 18)),
              const SizedBox(height: 8),
              _dropdown<ReceiptPaperType>(
                'Printer / paper type',
                cfg.paperType,
                ReceiptPaperType.values,
                (t) => t.label,
                (t) => _update(cfg.copyWith(paperType: t)),
              ),
              const SizedBox(height: 8),
              _dropdown<ReceiptFontScale>(
                'Font size',
                cfg.fontScale,
                ReceiptFontScale.values,
                (t) => t.label,
                (t) => _update(cfg.copyWith(fontScale: t)),
              ),
              if (cfg.paperType != ReceiptPaperType.a4)
                const Padding(
                  padding: EdgeInsets.only(top: 6, left: 4),
                  child: Text(
                    'On thermal paper, Extra large or Largest is easiest for '
                    'customers to read. Long item names wrap; prices are '
                    'never cut off.',
                    style: TextStyle(
                        fontSize: 12, color: AppColors.charcoal500),
                  ),
                ),
              // Side margin — pulls the printout in from the paper edges so the
              // right-hand price column isn't clipped by the printer. Thermal
              // only (A4 has its own margins).
              if (cfg.paperType != ReceiptPaperType.a4) ...[
                const SizedBox(height: 12),
                Text('Side margin — ${cfg.sideMarginMm.toStringAsFixed(1)} mm',
                    style: const TextStyle(
                        fontSize: 13, fontWeight: FontWeight.w600)),
                Slider(
                  value: clampSideMargin(cfg.sideMarginMm),
                  min: 0,
                  max: kMaxSideMarginMm,
                  divisions: 30,
                  label: '${cfg.sideMarginMm.toStringAsFixed(1)} mm',
                  activeColor: AppColors.brand500,
                  onChanged: (v) =>
                      _update(cfg.copyWith(sideMarginMm: clampSideMargin(v))),
                ),
                const Text(
                  'If the price column is cut off the right edge, increase this. '
                  'The receipt stays centered with a gap on both sides.',
                  style: TextStyle(fontSize: 12, color: AppColors.charcoal500),
                ),
              ],
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Show item SKU under each line'),
                value: cfg.showItemSku,
                activeThumbColor: AppColors.brand500,
                onChanged: (v) => _update(cfg.copyWith(showItemSku: v)),
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        AppCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Content & layout', style: AppTypography.display(size: 18)),
              const SizedBox(height: 2),
              const Text('Toggle what prints, and drag to reorder.',
                  style: TextStyle(fontSize: 13, color: AppColors.charcoal500)),
              const SizedBox(height: 8),
              ReorderableListView.builder(
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                buildDefaultDragHandles: false,
                itemCount: cfg.sections.length,
                onReorder: _reorder,
                itemBuilder: (context, i) {
                  final s = cfg.sections[i];
                  return Padding(
                    key: ValueKey(s.section.wire),
                    padding: const EdgeInsets.symmetric(vertical: 2),
                    child: Row(
                      children: [
                        ReorderableDragStartListener(
                          index: i,
                          child: const Padding(
                            padding: EdgeInsets.only(right: 8),
                            child: Icon(Icons.drag_indicator_rounded,
                                color: AppColors.charcoal400),
                          ),
                        ),
                        Expanded(
                          child: Text(s.section.label,
                              style: TextStyle(
                                  color: s.enabled
                                      ? AppColors.charcoal900
                                      : AppColors.charcoal400)),
                        ),
                        Switch(
                          value: s.enabled,
                          activeThumbColor: AppColors.brand500,
                          onChanged: (v) => _toggleSection(i, v),
                        ),
                      ],
                    ),
                  );
                },
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _dropdown<T>(String label, T value, List<T> options,
      String Function(T) labelOf, ValueChanged<T> onChanged) {
    return InputDecorator(
      decoration: InputDecoration(labelText: label),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<T>(
          isExpanded: true,
          value: value,
          items: [
            for (final o in options)
              DropdownMenuItem(value: o, child: Text(labelOf(o))),
          ],
          onChanged: (v) {
            if (v != null) onChanged(v);
          },
        ),
      ),
    );
  }
}

class _Preview extends StatelessWidget {
  const _Preview({
    required this.settings,
    required this.config,
    required this.signature,
  });
  final StoreSettings settings;
  final ReceiptConfig config;
  final String signature;

  @override
  Widget build(BuildContext context) {
    // On web the printing package can't raster a PDF without pdf.js (which the
    // app doesn't load), so PdfPreview renders "Unable to display the document".
    // Preview from the same HTML the app actually prints on web instead.
    if (kIsWeb) {
      return buildReceiptPreview(
        innerHtml: wrapReceiptCopy(
            buildReceiptInnerHtml(_sampleSale, settings, config), config),
        css: buildReceiptScreenCss(),
        signature: signature,
      );
    }
    return PdfPreview(
      // Recreate the preview whenever the config changes so it re-renders.
      key: ValueKey(signature),
      useActions: false,
      canChangePageFormat: false,
      canChangeOrientation: false,
      canDebug: false,
      loadingWidget: const Center(child: CircularProgressIndicator()),
      pdfPreviewPageDecoration: const BoxDecoration(color: Colors.white),
      build: (_) => buildReceiptPdf(_sampleSale, settings, config),
    );
  }
}
