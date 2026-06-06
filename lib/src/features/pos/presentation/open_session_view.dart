import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/utils/formatters.dart';
import '../data/pos_repository.dart';

/// Shown when there's no open POS session — prompts for the opening cash float.
class OpenSessionView extends ConsumerStatefulWidget {
  const OpenSessionView({super.key});

  @override
  ConsumerState<OpenSessionView> createState() => _OpenSessionViewState();
}

class _OpenSessionViewState extends ConsumerState<OpenSessionView> {
  // Opening float is optional — a register may open with no cash. Leave blank
  // (or 0) to open with a zero float.
  final _cash = TextEditingController();
  bool _submitting = false;
  String? _error;

  @override
  void dispose() {
    _cash.dispose();
    super.dispose();
  }

  Future<void> _open() async {
    final amount = Formatters.parseMoney(_cash.text) ?? 0;
    setState(() {
      _submitting = true;
      _error = null;
    });
    try {
      await ref.read(posRepositoryProvider).openSession(amount);
      ref.invalidate(currentSessionProvider);
    } on ApiException catch (e) {
      setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 400),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                padding: const EdgeInsets.all(18),
                decoration: const BoxDecoration(
                    color: AppColors.brand50, shape: BoxShape.circle),
                child: const Icon(Icons.point_of_sale_rounded,
                    size: 40, color: AppColors.brand600),
              ),
              const SizedBox(height: 20),
              Text('Open a register session',
                  style: AppTypography.display(size: 24), textAlign: TextAlign.center),
              const SizedBox(height: 6),
              const Text(
                'Count your cash drawer and enter the opening float to start selling.',
                textAlign: TextAlign.center,
                style: TextStyle(color: AppColors.charcoal500),
              ),
              const SizedBox(height: 24),
              if (_error != null) ...[
                Text(_error!, style: const TextStyle(color: AppColors.danger)),
                const SizedBox(height: 12),
              ],
              TextField(
                controller: _cash,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                decoration: const InputDecoration(
                  labelText: 'Opening cash (optional)',
                  hintText: '0',
                  prefixText: '₵ ',
                ),
              ),
              const SizedBox(height: 20),
              SizedBox(
                width: double.infinity,
                height: 52,
                child: FilledButton(
                  onPressed: _submitting ? null : _open,
                  child: _submitting
                      ? const SizedBox(
                          height: 22,
                          width: 22,
                          child: CircularProgressIndicator(
                              strokeWidth: 2.4, color: Colors.white),
                        )
                      : const Text('Open session'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
