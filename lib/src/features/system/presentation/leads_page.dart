import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/config/app_config.dart';
import '../../../core/network/api_exception.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/async_value_view.dart';
import '../../../core/widgets/status_chip.dart';
import '../data/system_repository.dart';
import 'add_store_sheet.dart';
import 'console_scaffold.dart';
import 'lead_detail_sheet.dart';

/// Leads — every shop that wants to join, and how far along they are.
///
/// The workflow the page is built around: create an application link → send it
/// (WhatsApp) → the shop fills in the full form themselves → their answers land
/// here → "Create the store" opens the Add-store wizard already filled in.
/// Tapping a row opens the detail sheet, which is where all of that lives; the
/// row itself only has to answer "who is this and what is waiting on me?".
class LeadsPage extends StatelessWidget {
  const LeadsPage({super.key});

  @override
  Widget build(BuildContext context) {
    return const ConsolePage(
      title: 'Leads',
      subtitle: 'Shops that asked to join — and the application form you send them.',
      child: _LeadsTab(),
    );
  }
}

class _LeadsTab extends ConsumerStatefulWidget {
  const _LeadsTab();

  @override
  ConsumerState<_LeadsTab> createState() => _LeadsTabState();
}

class _LeadsTabState extends ConsumerState<_LeadsTab> {
  String _search = '';
  String _status = '';
  Timer? _debounce;
  bool _busy = false;

  static const _statuses = ['NEW', 'CONTACTED', 'CONVERTED', 'CLOSED'];

  @override
  void dispose() {
    _debounce?.cancel();
    super.dispose();
  }

  LeadsFilter get _filter => (search: _search, status: _status);

  void _onSearch(String value) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 350), () {
      if (mounted) setState(() => _search = value.trim());
    });
  }

  void _toast(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  /// Create a lead + its link in one step and put the link on the clipboard —
  /// the common case is "I just met a shop owner, send them the form".
  Future<void> _newInvite() async {
    final draft = await showDialog<_InviteDraft>(
      context: context,
      builder: (_) => const _NewInviteDialog(),
    );
    if (draft == null) return;

    setState(() => _busy = true);
    try {
      final lead = await ref.read(systemRepositoryProvider).createLead(
            name: draft.name,
            company: draft.company,
            phone: draft.phone,
          );
      ref.invalidate(signupLeadsProvider);
      if (!mounted) return;
      final url = AppConfig.applyUrl(lead.token ?? '');
      await Clipboard.setData(ClipboardData(
        text: 'Hi${draft.name.trim().isEmpty ? '' : ' ${draft.name.trim().split(' ').first}'}, '
            'this is goFoodBase. Please fill in your shop\'s details here so we '
            'can set you up — it takes about 3 minutes:\n$url',
      ));
      _toast('Link created and message copied — paste it into WhatsApp');
      if (mounted) await showLeadDetailSheet(context, lead);
    } on ApiException catch (e) {
      _toast(e.message);
    } catch (_) {
      _toast("Couldn't create the link. Please try again.");
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _copyLink(SignupLead lead) async {
    var target = lead;
    if ((target.token ?? '').isEmpty) {
      // Legacy lead from before links existed — mint one on the spot.
      try {
        target = await ref.read(systemRepositoryProvider).issueLeadLink(lead.id);
        ref.invalidate(signupLeadsProvider);
      } catch (_) {
        _toast("Couldn't create a link for this lead.");
        return;
      }
    }
    await Clipboard.setData(
        ClipboardData(text: AppConfig.applyUrl(target.token!)));
    _toast(lead.tokenRevoked
        ? 'Link copied — note it is currently turned off'
        : 'Application link copied');
  }

  Future<void> _setStatus(SignupLead lead, String status) async {
    setState(() => _busy = true);
    try {
      await ref.read(systemRepositoryProvider).updateLead(lead.id, status: status);
      ref.invalidate(signupLeadsProvider);
      _toast('${lead.title} marked ${status.toLowerCase()}');
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('$e'), backgroundColor: AppColors.danger));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _convert(SignupLead lead) async {
    final form = ref.read(leadFormProvider).valueOrNull;
    final mapped = mappedAnswersFor(form, lead);
    await showAddStoreSheet(
      context,
      initialName: mapped['storeName'] ?? lead.title,
      initialOwnerName: mapped['ownerName'] ?? lead.name,
      initialOwnerEmail: mapped['ownerEmail'] ?? lead.email,
      initialPhone: mapped['ownerPhone'] ?? lead.phone,
      leadId: lead.id,
    );
    ref.invalidate(signupLeadsProvider);
  }

  @override
  Widget build(BuildContext context) {
    final leads = ref.watch(signupLeadsProvider(_filter));
    // Warm the form definition so the detail sheet can label answers and the
    // convert action can map them without a spinner.
    ref.watch(leadFormProvider);

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 4),
          child: Row(
            children: [
              Expanded(
                child: TextField(
                  onChanged: _onSearch,
                  decoration: const InputDecoration(
                    prefixIcon: Icon(Icons.search_rounded, size: 20),
                    hintText: 'Search by name, shop, phone or email',
                    isDense: true,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              IconButton(
                tooltip: 'Edit the application form',
                icon: const Icon(Icons.tune_rounded, size: 20),
                onPressed: () => context.go('/system/lead-form'),
              ),
              IconButton(
                tooltip: 'Refresh',
                icon: const Icon(Icons.refresh_rounded, size: 20),
                onPressed: () => ref.invalidate(signupLeadsProvider),
              ),
              const SizedBox(width: 4),
              FilledButton.icon(
                onPressed: _busy ? null : _newInvite,
                icon: const Icon(Icons.add_link_rounded, size: 18),
                label: const Text('New application link'),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 4),
          child: Align(
            alignment: Alignment.centerLeft,
            child: Wrap(
              spacing: 6,
              children: [
                ChoiceChip(
                  label: const Text('All'),
                  selected: _status.isEmpty,
                  onSelected: (_) => setState(() => _status = ''),
                ),
                for (final s in _statuses)
                  ChoiceChip(
                    label: Text(s),
                    selected: _status == s,
                    onSelected: (_) => setState(() => _status = s),
                  ),
              ],
            ),
          ),
        ),
        Expanded(
          child: AsyncValueView(
            value: leads,
            onRetry: () => ref.invalidate(signupLeadsProvider(_filter)),
            data: (list) => list.isEmpty ? _emptyState() : _list(list),
          ),
        ),
      ],
    );
  }

  Widget _emptyState() {
    final filtered = _search.isNotEmpty || _status.isNotEmpty;
    if (filtered) {
      return const EmptyState(
        title: 'No matching leads',
        message: 'Try a different search or clear the status filter.',
        icon: Icons.search_off_rounded,
      );
    }
    // The first-run state is where the feature explains itself — a bare
    // "No leads" told staff nothing about how one gets here.
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(28),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 460),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 56,
                height: 56,
                decoration: const BoxDecoration(
                    color: AppColors.cream200, shape: BoxShape.circle),
                child: const Icon(Icons.person_add_alt_rounded,
                    size: 26, color: AppColors.brand600),
              ),
              const SizedBox(height: 16),
              Text('No leads yet',
                  style: AppTypography.display(size: 21, color: AppColors.charcoal950)),
              const SizedBox(height: 8),
              const Text(
                'Leads arrive two ways: someone taps "Get started" on the '
                'landing page, or you create an application link here and send '
                'it to a shop. They fill in their own details, and their '
                'answers become the new store.',
                textAlign: TextAlign.center,
                style: TextStyle(
                    fontSize: 13.5, color: AppColors.charcoal500, height: 1.55),
              ),
              const SizedBox(height: 20),
              FilledButton.icon(
                onPressed: _busy ? null : _newInvite,
                icon: const Icon(Icons.add_link_rounded, size: 18),
                label: const Text('Create the first application link'),
              ),
              const SizedBox(height: 8),
              TextButton(
                onPressed: () => context.go('/system/lead-form'),
                child: const Text('See what the form asks →'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _list(List<SignupLead> list) => ListView.separated(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
        itemCount: list.length,
        separatorBuilder: (_, __) => const Divider(height: 1),
        itemBuilder: (context, i) => _row(list[i]),
      );

  Widget _row(SignupLead lead) {
    final bits = [
      if (lead.company.isNotEmpty && lead.name.isNotEmpty) lead.name,
      if (lead.phone.isNotEmpty) lead.phone,
      if (lead.businessType.isNotEmpty) lead.businessType,
      if (lead.createdAt != null) Formatters.smartDate(lead.createdAt!),
    ];

    return ListTile(
      contentPadding: const EdgeInsets.symmetric(vertical: 4),
      enabled: !_busy,
      leading: CircleAvatar(
        radius: 18,
        backgroundColor: AppColors.cream100,
        child: Text(
          lead.title.characters.first.toUpperCase(),
          style: const TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w700,
              color: AppColors.charcoal700),
        ),
      ),
      title: Row(
        children: [
          Flexible(
            child: Text(lead.title,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontWeight: FontWeight.w600)),
          ),
          const SizedBox(width: 8),
          StatusChip(lead.status, tone: leadStatusTone(lead.status)),
          const SizedBox(width: 6),
          _ProgressPill(lead: lead),
        ],
      ),
      subtitle: Padding(
        padding: const EdgeInsets.only(top: 2),
        child: Text(
          bits.join(' · '),
          overflow: TextOverflow.ellipsis,
          style: AppTypography.mono(size: 11.5, color: AppColors.charcoal500),
        ),
      ),
      trailing: PopupMenuButton<String>(
        tooltip: 'Lead actions',
        enabled: !_busy,
        icon: const Icon(Icons.more_vert_rounded,
            size: 20, color: AppColors.charcoal500),
        onSelected: (a) => switch (a) {
          'open' => showLeadDetailSheet(context, lead),
          'link' => _copyLink(lead),
          'convert' => _convert(lead),
          'contacted' => _setStatus(lead, 'CONTACTED'),
          'close' => _setStatus(lead, 'CLOSED'),
          'reopen' => _setStatus(lead, 'NEW'),
          _ => null,
        },
        itemBuilder: (_) => [
          const PopupMenuItem(
            value: 'open',
            child: _MenuRow(Icons.open_in_new_rounded, 'Open lead'),
          ),
          const PopupMenuItem(
            value: 'link',
            child: _MenuRow(Icons.link_rounded, 'Copy application link'),
          ),
          if (!lead.isConverted)
            const PopupMenuItem(
              value: 'convert',
              child: _MenuRow(Icons.add_business_rounded, 'Create the store…'),
            ),
          if (lead.status == 'NEW')
            const PopupMenuItem(
              value: 'contacted',
              child: _MenuRow(Icons.call_outlined, 'Mark contacted'),
            ),
          if (lead.status == 'CLOSED' || lead.status == 'DISMISSED')
            const PopupMenuItem(
              value: 'reopen',
              child: _MenuRow(Icons.undo_rounded, 'Reopen'),
            )
          else if (!lead.isConverted)
            const PopupMenuItem(
              value: 'close',
              child: _MenuRow(Icons.close_rounded, 'Close lead', danger: true),
            ),
        ],
      ),
      onTap: _busy ? null : () => showLeadDetailSheet(context, lead),
    );
  }
}

/// How far the applicant has got, at a glance — the column staff scan for.
class _ProgressPill extends StatelessWidget {
  const _ProgressPill({required this.lead});

  final SignupLead lead;

  @override
  Widget build(BuildContext context) {
    if (lead.isConverted) return const SizedBox.shrink();
    final (color, icon) = lead.submitted
        ? (AppColors.sage500, Icons.check_circle_rounded)
        : lead.openedAt != null
            ? (AppColors.warning, Icons.visibility_outlined)
            : (AppColors.charcoal400, Icons.hourglass_empty_rounded);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 11, color: color),
          const SizedBox(width: 4),
          Text(
            lead.progressLabel,
            style: TextStyle(
                fontSize: 10.5, fontWeight: FontWeight.w700, color: color),
          ),
        ],
      ),
    );
  }
}

class _MenuRow extends StatelessWidget {
  const _MenuRow(this.icon, this.label, {this.danger = false});

  final IconData icon;
  final String label;
  final bool danger;

  @override
  Widget build(BuildContext context) {
    final color = danger ? AppColors.danger : null;
    return ListTile(
      dense: true,
      contentPadding: EdgeInsets.zero,
      leading: Icon(icon, size: 19, color: color),
      title: Text(label, style: TextStyle(color: color)),
    );
  }
}

typedef _InviteDraft = ({String name, String company, String phone});

/// Everything here is optional — a bare link is a valid invite, and the shop
/// fills in the rest themselves. Anything you do type is pre-filled for them.
class _NewInviteDialog extends StatefulWidget {
  const _NewInviteDialog();

  @override
  State<_NewInviteDialog> createState() => _NewInviteDialogState();
}

class _NewInviteDialogState extends State<_NewInviteDialog> {
  final _company = TextEditingController();
  final _name = TextEditingController();
  final _phone = TextEditingController();

  @override
  void dispose() {
    _company.dispose();
    _name.dispose();
    _phone.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('New application link'),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Creates a private link for one shop. Everything below is '
              'optional — whatever you fill in is waiting for them when they '
              'open it.',
              style: TextStyle(
                  fontSize: 13, color: AppColors.charcoal600, height: 1.45),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: _company,
              autofocus: true,
              textCapitalization: TextCapitalization.words,
              decoration: const InputDecoration(
                labelText: 'Shop name',
                hintText: "e.g. Mama Aku's Kitchen",
                isDense: true,
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _name,
              textCapitalization: TextCapitalization.words,
              decoration: const InputDecoration(
                  labelText: 'Contact person', isDense: true),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _phone,
              keyboardType: TextInputType.phone,
              decoration: const InputDecoration(
                  labelText: 'Phone / WhatsApp', isDense: true),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop((
            name: _name.text.trim(),
            company: _company.text.trim(),
            phone: _phone.text.trim(),
          )),
          child: const Text('Create link'),
        ),
      ],
    );
  }
}
