import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/widgets/async_value_view.dart';
import '../data/system_repository.dart';
import 'console_scaffold.dart';
import 'tenant_picker.dart';

/// Support Login — sign in to a store as an administrator to help them.
///
/// A faithful port of the reference portal's `/system/support` page: a
/// standing amber "everything is recorded" warning (which is why "Log in as"
/// is one click, no reason prompt), a search box, and a clean bordered list of
/// stores with a dark **Log in as** button per row. Starting a session
/// navigates straight into the store's app with the support banner on top;
/// sessions expire after an hour — re-enter if you need longer.
class SupportLoginPage extends StatelessWidget {
  const SupportLoginPage({super.key});

  @override
  Widget build(BuildContext context) => const ConsolePage(
        title: 'Support login',
        subtitle:
            'Sign in to a store as an administrator to help them. Your access '
            'is logged and time-limited.',
        child: _SupportLoginBody(),
      );
}

class _SupportLoginBody extends ConsumerStatefulWidget {
  const _SupportLoginBody();

  @override
  ConsumerState<_SupportLoginBody> createState() => _SupportLoginBodyState();
}

class _SupportLoginBodyState extends ConsumerState<_SupportLoginBody> {
  String _search = '';
  Timer? _debounce;

  /// The row whose session is starting — every button disables while one is
  /// busy, exactly like the reference page.
  String? _busyId;

  @override
  void dispose() {
    _debounce?.cancel();
    super.dispose();
  }

  void _onSearch(String value) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 350), () {
      if (mounted) setState(() => _search = value.trim());
    });
  }

  Future<void> _logInAs(SystemTenant t) async {
    setState(() => _busyId = t.id);
    final ok = await startSupportSession(context, ref, t);
    if (mounted && !ok) setState(() => _busyId = null);
  }

  @override
  Widget build(BuildContext context) {
    final results = ref.watch(systemTenantsProvider(_search));

    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 32),
      children: [
        // The standing warning that stands in for a per-session reason prompt.
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
          decoration: BoxDecoration(
            color: const Color(0xFFFBF1DD),
            borderRadius: BorderRadius.circular(12),
            border:
                Border.all(color: AppColors.warning.withValues(alpha: 0.45)),
          ),
          child: const Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.gpp_maybe_outlined,
                  size: 18, color: AppColors.warning),
              SizedBox(width: 10),
              Expanded(
                child: Text(
                  'Everything you do during a support session is recorded in '
                  "the audit log against your account. Exit as soon as you're "
                  'done.',
                  style:
                      TextStyle(fontSize: 13, color: AppColors.charcoal700),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),
        TextField(
          onChanged: _onSearch,
          decoration: const InputDecoration(
            prefixIcon: Icon(Icons.search_rounded, size: 20),
            hintText: 'Search stores by name or slug…',
            isDense: true,
          ),
        ),
        const SizedBox(height: 14),
        AsyncValueView(
          value: results,
          onRetry: () => ref.invalidate(systemTenantsProvider(_search)),
          data: (page) => page.tenants.isEmpty
              ? Container(
                  padding: const EdgeInsets.symmetric(vertical: 44),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: AppColors.cream300),
                  ),
                  child: const Center(
                    child: Text('No stores found.',
                        style: TextStyle(
                            fontSize: 13, color: AppColors.charcoal500)),
                  ),
                )
              : Container(
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: AppColors.cream300),
                  ),
                  child: Column(
                    children: [
                      for (var i = 0; i < page.tenants.length; i++) ...[
                        if (i > 0)
                          const Divider(
                              height: 1, color: AppColors.charcoal100),
                        _StoreRow(
                          tenant: page.tenants[i],
                          busy: _busyId != null,
                          starting: _busyId == page.tenants[i].id,
                          onLogInAs: () => _logInAs(page.tenants[i]),
                        ),
                      ],
                    ],
                  ),
                ),
        ),
      ],
    );
  }
}

class _StoreRow extends StatelessWidget {
  const _StoreRow({
    required this.tenant,
    required this.busy,
    required this.starting,
    required this.onLogInAs,
  });

  final SystemTenant tenant;
  final bool busy;
  final bool starting;
  final VoidCallback onLogInAs;

  @override
  Widget build(BuildContext context) {
    final inactive = tenant.status != 'ACTIVE' && tenant.status != 'TRIAL';
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 13),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        tenant.name,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                            fontSize: 14, fontWeight: FontWeight.w700),
                      ),
                    ),
                    if (inactive) ...[
                      const SizedBox(width: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 8, vertical: 2),
                        decoration: BoxDecoration(
                          color: AppColors.charcoal100,
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Text(
                          tenant.status.toLowerCase(),
                          style: AppTypography.mono(
                            size: 9.5,
                            weight: FontWeight.w600,
                            color: AppColors.charcoal500,
                          ).copyWith(letterSpacing: 0.6),
                        ),
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 2),
                Text(
                  tenant.slug,
                  style: AppTypography.mono(
                      size: 11.5, color: AppColors.charcoal400),
                ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          FilledButton.icon(
            onPressed: busy ? null : onLogInAs,
            style: FilledButton.styleFrom(
              backgroundColor: AppColors.charcoal950,
              foregroundColor: Colors.white,
              disabledBackgroundColor:
                  AppColors.charcoal950.withValues(alpha: 0.5),
              disabledForegroundColor: Colors.white70,
              minimumSize: const Size(0, 38),
              padding: const EdgeInsets.symmetric(horizontal: 14),
              textStyle: const TextStyle(
                  fontSize: 13, fontWeight: FontWeight.w600),
            ),
            icon: starting
                ? const SizedBox(
                    height: 15,
                    width: 15,
                    child: CircularProgressIndicator(
                        strokeWidth: 2, color: Colors.white))
                : const Icon(Icons.login_rounded, size: 16),
            label: const Text('Log in as'),
          ),
        ],
      ),
    );
  }
}
