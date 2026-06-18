import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';
import 'package:share_plus/share_plus.dart';

import '../../../../core/network/api_exception.dart';
import '../../../../core/theme/app_colors.dart';
import '../../data/customers_repository.dart';
import '../data/customer_import_repository.dart';

const _xlsxMime =
    'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet';
const _maxImages = 10;

/// Opens the bulk-import flow as a scroll-controlled bottom sheet.
Future<void> showCustomerImportSheet(BuildContext context) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.white,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
    ),
    builder: (_) => const _ImportSheet(),
  );
}

enum _Step { choose, excel, scan, preview, result }

class _RowCtrl {
  _RowCtrl(ImportRow r)
      : name = TextEditingController(text: r.name),
        phone = TextEditingController(text: r.phone);
  final TextEditingController name;
  final TextEditingController phone;

  ImportRow toRow() => ImportRow(name: name.text, phone: phone.text);
  bool get isValid => phone.text.trim().isNotEmpty;

  void dispose() {
    name.dispose();
    phone.dispose();
  }
}

class _ImportSheet extends ConsumerStatefulWidget {
  const _ImportSheet();

  @override
  ConsumerState<_ImportSheet> createState() => _ImportSheetState();
}

class _ImportSheetState extends ConsumerState<_ImportSheet> {
  _Step _step = _Step.choose;
  bool _busy = false;
  String? _error;

  // Pending OCR images (filename -> bytes).
  final List<MapEntry<String, Uint8List>> _images = [];

  // Editable preview rows.
  final List<_RowCtrl> _rows = [];

  // Optional group to assign every imported customer to (preview step).
  String? _groupId;

  ImportResult? _result;

  CustomerImportRepository get _repo =>
      ref.read(customerImportRepositoryProvider);

  @override
  void dispose() {
    for (final r in _rows) {
      r.dispose();
    }
    super.dispose();
  }

  void _loadRows(List<ImportRow> rows) {
    for (final r in _rows) {
      r.dispose();
    }
    _rows
      ..clear()
      ..addAll(rows.map(_RowCtrl.new));
    if (_rows.isEmpty) _rows.add(_RowCtrl(ImportRow()));
  }

  Future<void> _run(Future<void> Function() action) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await action();
    } on ApiException catch (e) {
      setState(() => _error = e.message);
    } catch (_) {
      setState(() => _error = 'Something went wrong. Please try again.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  // ---- Excel ----

  Future<void> _downloadTemplate() => _run(() async {
        final bytes = await _repo.downloadTemplate();
        await Share.shareXFiles([
          XFile.fromData(
            bytes,
            name: 'customer-import-template.xlsx',
            mimeType: _xlsxMime,
          ),
        ], fileNameOverrides: const ['customer-import-template.xlsx']);
      });

  Future<void> _pickExcel() => _run(() async {
        final res = await FilePicker.platform.pickFiles(
          type: FileType.custom,
          allowedExtensions: const ['xlsx', 'xls', 'csv'],
          withData: true,
        );
        if (res == null || res.files.isEmpty) return;
        final file = res.files.single;
        final bytes = file.bytes;
        if (bytes == null) {
          setState(() => _error = 'Could not read the selected file.');
          return;
        }
        final rows = await _repo.parseExcel(bytes, file.name);
        setState(() {
          _loadRows(rows);
          _step = _Step.preview;
        });
      });

  // ---- OCR ----

  Future<void> _addFromGallery() => _run(() async {
        final picked = await ImagePicker().pickMultiImage();
        await _appendImages(picked);
      });

  Future<void> _addFromCamera() => _run(() async {
        final shot = await ImagePicker().pickImage(source: ImageSource.camera);
        if (shot != null) await _appendImages([shot]);
      });

  Future<void> _appendImages(List<XFile> picked) async {
    for (final x in picked) {
      if (_images.length >= _maxImages) break;
      final bytes = await x.readAsBytes();
      _images.add(MapEntry(x.name, bytes));
    }
    setState(() {});
  }

  Future<void> _runOcr() => _run(() async {
        final rows = await _repo.ocrImages(_images);
        setState(() {
          _loadRows(rows);
          _step = _Step.preview;
        });
      });

  // ---- Commit ----

  List<ImportRow> get _validRows => _rows
      .where((r) => r.isValid && r.name.text.trim().isNotEmpty)
      .map((r) => r.toRow())
      .toList();

  Future<void> _commit() => _run(() async {
        final result = await _repo.commit(_validRows, groupId: _groupId);
        setState(() {
          _result = result;
          _step = _Step.result;
        });
      });

  void _finish() {
    ref.invalidate(customersListProvider);
    ref.invalidate(customerStatsProvider);
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final viewInsets = MediaQuery.of(context).viewInsets.bottom;
    final maxHeight = MediaQuery.of(context).size.height * 0.92;
    return Padding(
      padding: EdgeInsets.only(bottom: viewInsets),
      child: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: 760, maxHeight: maxHeight),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              _header(),
              if (_error != null) _errorBanner(_error!),
              Flexible(child: _body()),
            ],
          ),
        ),
      ),
    );
  }

  Widget _header() {
    final (title, subtitle) = switch (_step) {
      _Step.choose => ('Import customers', 'Add many customers at once'),
      _Step.excel => ('Upload a spreadsheet', 'Download the template, fill it, upload'),
      _Step.scan => ('Scan images', 'We read names & phone numbers for you'),
      _Step.preview => ('Review & confirm', 'Check the rows before importing'),
      _Step.result => ('Import complete', null),
    };
    final canGoBack = _step == _Step.excel ||
        _step == _Step.scan ||
        (_step == _Step.preview);
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 18, 12, 8),
      child: Row(
        children: [
          if (canGoBack)
            IconButton(
              icon: const Icon(Icons.arrow_back_rounded),
              onPressed: _busy ? null : _back,
            ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title,
                    style: const TextStyle(
                        fontSize: 18, fontWeight: FontWeight.w700)),
                if (subtitle != null)
                  Text(subtitle,
                      style: TextStyle(
                          fontSize: 13, color: Colors.grey.shade600)),
              ],
            ),
          ),
          IconButton(
            icon: const Icon(Icons.close_rounded),
            onPressed: () => Navigator.of(context).pop(),
          ),
        ],
      ),
    );
  }

  void _back() {
    setState(() {
      _error = null;
      if (_step == _Step.preview) {
        // Return to whichever source the rows came from.
        _step = _images.isNotEmpty ? _Step.scan : _Step.excel;
      } else {
        _step = _Step.choose;
      }
    });
  }

  Widget _body() {
    return switch (_step) {
      _Step.choose => _chooser(),
      _Step.excel => _excelView(),
      _Step.scan => _scanView(),
      _Step.preview => _previewView(),
      _Step.result => _resultView(),
    };
  }

  // ---- Step: chooser ----

  Widget _chooser() {
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(20, 4, 20, 28),
      child: LayoutBuilder(builder: (context, c) {
        final cards = [
          _ModeCard(
            icon: Icons.table_chart_rounded,
            title: 'Upload Excel',
            subtitle: 'Download a template, fill in names & phones, upload it.',
            tone: AppColors.sage500,
            onTap: () => setState(() => _step = _Step.excel),
          ),
          _ModeCard(
            icon: Icons.document_scanner_rounded,
            title: 'Scan images',
            subtitle: 'Photograph a list and let AI extract the customers.',
            tone: AppColors.brand500,
            onTap: () => setState(() => _step = _Step.scan),
          ),
        ];
        if (c.maxWidth >= 560) {
          return Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(child: cards[0]),
              const SizedBox(width: 14),
              Expanded(child: cards[1]),
            ],
          );
        }
        return Column(
          children: [cards[0], const SizedBox(height: 14), cards[1]],
        );
      }),
    );
  }

  // ---- Step: excel ----

  Widget _excelView() {
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(20, 4, 20, 28),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _InfoTile(
            step: '1',
            title: 'Download the template',
            body: 'A spreadsheet with Name and Phone columns.',
            action: OutlinedButton.icon(
              onPressed: _busy ? null : _downloadTemplate,
              icon: const Icon(Icons.download_rounded, size: 18),
              label: const Text('Template'),
            ),
          ),
          const SizedBox(height: 14),
          _InfoTile(
            step: '2',
            title: 'Fill it in',
            body: 'One customer per row. Phone is required, name recommended.',
          ),
          const SizedBox(height: 14),
          _InfoTile(
            step: '3',
            title: 'Upload your file',
            body: 'We\'ll show the rows so you can review before importing.',
            action: FilledButton.icon(
              onPressed: _busy ? null : _pickExcel,
              icon: _busy
                  ? const _MiniSpinner()
                  : const Icon(Icons.upload_file_rounded, size: 18),
              label: const Text('Choose file'),
            ),
          ),
        ],
      ),
    );
  }

  // ---- Step: scan ----

  Widget _scanView() {
    final full = _images.length >= _maxImages;
    return Column(
      children: [
        Expanded(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Wrap(
                  spacing: 12,
                  runSpacing: 12,
                  children: [
                    OutlinedButton.icon(
                      onPressed: _busy || full ? null : _addFromCamera,
                      icon: const Icon(Icons.photo_camera_rounded, size: 18),
                      label: const Text('Take photo'),
                    ),
                    OutlinedButton.icon(
                      onPressed: _busy || full ? null : _addFromGallery,
                      icon: const Icon(Icons.photo_library_rounded, size: 18),
                      label: const Text('Choose images'),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                if (_images.isEmpty)
                  _EmptyHint(
                    icon: Icons.image_outlined,
                    text:
                        'Add up to $_maxImages photos of a customer list. Clear, well-lit images work best.',
                  )
                else
                  _ImageGrid(
                    images: _images,
                    onRemove: _busy
                        ? null
                        : (i) => setState(() => _images.removeAt(i)),
                  ),
                if (full)
                  Padding(
                    padding: const EdgeInsets.only(top: 10),
                    child: Text('Maximum $_maxImages images reached.',
                        style: TextStyle(
                            fontSize: 12, color: Colors.grey.shade600)),
                  ),
              ],
            ),
          ),
        ),
        _bottomBar(
          child: FilledButton.icon(
            onPressed: _busy || _images.isEmpty ? null : _runOcr,
            icon: _busy
                ? const _MiniSpinner()
                : const Icon(Icons.auto_awesome_rounded, size: 18),
            label: Text(_busy ? 'Reading…' : 'Extract customers'),
          ),
        ),
      ],
    );
  }

  // ---- Step: preview ----

  Widget _previewView() {
    final validCount = _validRows.length;
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
          child: _GroupAssignField(
            value: _groupId,
            onChanged: _busy ? null : (id) => setState(() => _groupId = id),
          ),
        ),
        Expanded(
          child: ListView.separated(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
            itemCount: _rows.length + 1,
            separatorBuilder: (_, __) => const SizedBox(height: 8),
            itemBuilder: (context, i) {
              if (i == _rows.length) {
                return Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(
                    onPressed: _busy
                        ? null
                        : () =>
                            setState(() => _rows.add(_RowCtrl(ImportRow()))),
                    icon: const Icon(Icons.add_rounded, size: 18),
                    label: const Text('Add row'),
                  ),
                );
              }
              return _PreviewRow(
                key: ValueKey(_rows[i]),
                ctrl: _rows[i],
                onChanged: () => setState(() {}),
                onRemove: _busy
                    ? null
                    : () => setState(() => _rows.removeAt(i).dispose()),
              );
            },
          ),
        ),
        _bottomBar(
          child: Row(
            children: [
              Expanded(
                child: Text(
                  validCount == 0
                      ? 'Add at least one row with a phone number'
                      : '$validCount ${validCount == 1 ? 'customer' : 'customers'} ready',
                  style: TextStyle(fontSize: 13, color: Colors.grey.shade700),
                ),
              ),
              FilledButton.icon(
                onPressed: _busy || validCount == 0 ? null : _commit,
                icon: _busy
                    ? const _MiniSpinner()
                    : const Icon(Icons.check_rounded, size: 18),
                label: Text(_busy ? 'Importing…' : 'Import $validCount'),
              ),
            ],
          ),
        ),
      ],
    );
  }

  // ---- Step: result ----

  Widget _resultView() {
    final r = _result;
    return Column(
      children: [
        Expanded(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: _ResultStat(
                        value: r?.created ?? 0,
                        label: 'Created',
                        tone: AppColors.success,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: _ResultStat(
                        value: r?.skipped ?? 0,
                        label: 'Skipped',
                        tone: AppColors.warning,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: _ResultStat(
                        value: r?.errors.length ?? 0,
                        label: 'Errors',
                        tone: AppColors.danger,
                      ),
                    ),
                  ],
                ),
                if (r != null && r.skipped > 0)
                  Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: Text(
                      'Skipped rows were already in your customer list (matched by phone).',
                      style:
                          TextStyle(fontSize: 12.5, color: Colors.grey.shade600),
                    ),
                  ),
                if (r != null && r.errors.isNotEmpty) ...[
                  const SizedBox(height: 16),
                  const Align(
                    alignment: Alignment.centerLeft,
                    child: Text('Rows with problems',
                        style: TextStyle(fontWeight: FontWeight.w600)),
                  ),
                  const SizedBox(height: 8),
                  for (final e in r.errors)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 6),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Icon(Icons.error_outline_rounded,
                              size: 16, color: AppColors.danger),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text('Row ${e.row}: ${e.message}',
                                style: const TextStyle(fontSize: 13)),
                          ),
                        ],
                      ),
                    ),
                ],
              ],
            ),
          ),
        ),
        _bottomBar(
          child: FilledButton(
            onPressed: _finish,
            child: const Text('Done'),
          ),
        ),
      ],
    );
  }

  // ---- shared chrome ----

  Widget _bottomBar({required Widget child}) {
    return Container(
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: Colors.grey.shade200)),
      ),
      child: SizedBox(width: double.infinity, child: child),
    );
  }

  Widget _errorBanner(String message) {
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.fromLTRB(20, 0, 20, 8),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: AppColors.danger.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          Icon(Icons.error_outline_rounded, size: 18, color: AppColors.danger),
          const SizedBox(width: 10),
          Expanded(
            child: Text(message,
                style: TextStyle(fontSize: 13, color: AppColors.danger)),
          ),
        ],
      ),
    );
  }
}

// ===================== sub-widgets =====================

/// "Assign all to group" dropdown shown on the preview step. Populated from
/// [customerGroupsProvider] with a leading "None" option. Hidden entirely when
/// the tenant has no groups (or while they are still loading).
class _GroupAssignField extends ConsumerWidget {
  const _GroupAssignField({required this.value, required this.onChanged});
  final String? value;
  final ValueChanged<String?>? onChanged;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final groups = ref.watch(customerGroupsProvider);
    return groups.maybeWhen(
      data: (list) {
        if (list.isEmpty) return const SizedBox.shrink();
        // Guard against a stale selection (e.g. a group deleted meanwhile).
        final selected =
            list.any((g) => g.id == value) ? value : null;
        return DropdownButtonFormField<String?>(
          initialValue: selected,
          isExpanded: true,
          decoration: const InputDecoration(
            labelText: 'Assign all to group (optional)',
            isDense: true,
            prefixIcon: Icon(Icons.sell_outlined, size: 18),
            border: OutlineInputBorder(),
          ),
          items: [
            const DropdownMenuItem<String?>(value: null, child: Text('None')),
            for (final g in list)
              DropdownMenuItem<String?>(
                value: g.id,
                child: Text(g.name, overflow: TextOverflow.ellipsis),
              ),
          ],
          onChanged: onChanged,
        );
      },
      orElse: () => const SizedBox.shrink(),
    );
  }
}

class _ModeCard extends StatelessWidget {
  const _ModeCard({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.tone,
    required this.onTap,
  });
  final IconData icon;
  final String title;
  final String subtitle;
  final Color tone;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(16),
      child: Container(
        padding: const EdgeInsets.all(18),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: Colors.grey.shade200),
          color: Colors.grey.shade50,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: tone.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Icon(icon, color: tone, size: 24),
            ),
            const SizedBox(height: 14),
            Text(title,
                style:
                    const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
            const SizedBox(height: 4),
            Text(subtitle,
                style: TextStyle(fontSize: 13, color: Colors.grey.shade600)),
          ],
        ),
      ),
    );
  }
}

class _InfoTile extends StatelessWidget {
  const _InfoTile({
    required this.step,
    required this.title,
    required this.body,
    this.action,
  });
  final String step;
  final String title;
  final String body;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Colors.grey.shade200),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          CircleAvatar(
            radius: 14,
            backgroundColor: AppColors.sage500.withValues(alpha: 0.15),
            child: Text(step,
                style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: AppColors.sage500)),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title,
                    style: const TextStyle(fontWeight: FontWeight.w600)),
                const SizedBox(height: 2),
                Text(body,
                    style:
                        TextStyle(fontSize: 13, color: Colors.grey.shade600)),
                if (action != null) ...[
                  const SizedBox(height: 12),
                  Align(alignment: Alignment.centerLeft, child: action!),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _PreviewRow extends StatelessWidget {
  const _PreviewRow({
    super.key,
    required this.ctrl,
    required this.onChanged,
    required this.onRemove,
  });
  final _RowCtrl ctrl;
  final VoidCallback onChanged;
  final VoidCallback? onRemove;

  @override
  Widget build(BuildContext context) {
    final nameText = ctrl.name.text.trim();
    final phoneText = ctrl.phone.text.trim();
    // Only nudge once a row is "active" (the other field has content), so a
    // blank trailing row doesn't show two red errors at once.
    final phoneMissing = phoneText.isEmpty && nameText.isNotEmpty;
    final nameMissing = nameText.isEmpty && phoneText.isNotEmpty;
    return LayoutBuilder(builder: (context, c) {
      final narrow = c.maxWidth < 460;
      final name = _field(
        controller: ctrl.name,
        hint: 'Name',
        icon: Icons.person_outline_rounded,
        errorText: nameMissing ? 'Required' : null,
        onChanged: onChanged,
      );
      final phone = _field(
        controller: ctrl.phone,
        hint: 'Phone',
        icon: Icons.phone_outlined,
        keyboardType: TextInputType.phone,
        errorText: phoneMissing ? 'Required' : null,
        onChanged: onChanged,
      );
      final remove = IconButton(
        icon: const Icon(Icons.delete_outline_rounded),
        color: Colors.grey.shade500,
        onPressed: onRemove,
      );
      if (narrow) {
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Column(
                children: [name, const SizedBox(height: 8), phone],
              ),
            ),
            remove,
          ],
        );
      }
      return Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(child: name),
          const SizedBox(width: 10),
          Expanded(child: phone),
          remove,
        ],
      );
    });
  }

  Widget _field({
    required TextEditingController controller,
    required String hint,
    required IconData icon,
    required VoidCallback onChanged,
    TextInputType? keyboardType,
    String? errorText,
  }) {
    return TextField(
      controller: controller,
      keyboardType: keyboardType,
      onChanged: (_) => onChanged(),
      decoration: InputDecoration(
        isDense: true,
        hintText: hint,
        prefixIcon: Icon(icon, size: 18),
        errorText: errorText,
        border: const OutlineInputBorder(),
      ),
    );
  }
}

class _ImageGrid extends StatelessWidget {
  const _ImageGrid({required this.images, required this.onRemove});
  final List<MapEntry<String, Uint8List>> images;
  final void Function(int index)? onRemove;

  @override
  Widget build(BuildContext context) {
    return GridView.builder(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
        maxCrossAxisExtent: 120,
        mainAxisSpacing: 10,
        crossAxisSpacing: 10,
        childAspectRatio: 0.85,
      ),
      itemCount: images.length,
      itemBuilder: (context, i) {
        return Stack(
          fit: StackFit.expand,
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(10),
              child: Image.memory(images[i].value, fit: BoxFit.cover),
            ),
            if (onRemove != null)
              Positioned(
                top: 2,
                right: 2,
                child: InkWell(
                  onTap: () => onRemove!(i),
                  child: Container(
                    padding: const EdgeInsets.all(3),
                    decoration: const BoxDecoration(
                      color: Colors.black54,
                      shape: BoxShape.circle,
                    ),
                    child: const Icon(Icons.close_rounded,
                        size: 14, color: Colors.white),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}

class _EmptyHint extends StatelessWidget {
  const _EmptyHint({required this.icon, required this.text});
  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 28),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(14),
        color: Colors.grey.shade50,
        border: Border.all(color: Colors.grey.shade200),
      ),
      child: Column(
        children: [
          Icon(icon, size: 32, color: Colors.grey.shade400),
          const SizedBox(height: 10),
          Text(text,
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 13, color: Colors.grey.shade600)),
        ],
      ),
    );
  }
}

class _ResultStat extends StatelessWidget {
  const _ResultStat(
      {required this.value, required this.label, required this.tone});
  final int value;
  final String label;
  final Color tone;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 18),
      decoration: BoxDecoration(
        color: tone.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Column(
        children: [
          Text('$value',
              style: TextStyle(
                  fontSize: 26, fontWeight: FontWeight.w800, color: tone)),
          const SizedBox(height: 2),
          Text(label,
              style: TextStyle(fontSize: 12.5, color: Colors.grey.shade700)),
        ],
      ),
    );
  }
}

class _MiniSpinner extends StatelessWidget {
  const _MiniSpinner();

  @override
  Widget build(BuildContext context) {
    return const SizedBox(
      width: 16,
      height: 16,
      child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
    );
  }
}
