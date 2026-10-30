import 'package:flutter/material.dart';

import '../../../core/theme/app_colors.dart';

/// The storefront editors' Save bar: pinned under the page on an opaque strip
/// (a disabled button floating over the list let the content show through).
/// Reads "Saved" when there is nothing to save.
class StorefrontSaveBar extends StatelessWidget {
  const StorefrontSaveBar({
    super.key,
    required this.dirty,
    required this.saving,
    required this.onSave,
  });

  final bool dirty;
  final bool saving;
  final VoidCallback onSave;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: const BoxDecoration(
        color: Colors.white,
        border: Border(top: BorderSide(color: AppColors.cream200)),
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
          child: Center(
            heightFactor: 1,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 728),
              child: SizedBox(
                width: double.infinity,
                height: 48,
                child: FilledButton.icon(
                  onPressed: dirty && !saving ? onSave : null,
                  icon: saving
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(
                            strokeWidth: 2.2,
                            color: Colors.white,
                          ),
                        )
                      : Icon(
                          dirty ? Icons.save_rounded : Icons.check_rounded,
                          size: 18,
                        ),
                  label: Text(
                    saving
                        ? 'Saving…'
                        : dirty
                        ? 'Save changes'
                        : 'Saved',
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
