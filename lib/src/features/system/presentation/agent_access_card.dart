import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/app_card.dart';
import '../../../core/widgets/async_value_view.dart';
import '../../../core/widgets/status_chip.dart';
import '../data/system_repository.dart';

// The canonical public API host. Staff copy prompts for agents running
// anywhere, so this must be absolute — the app's own (often relative)
// AppConfig.apiBaseUrl is not usable in a prompt.
const _kAgentApiBase = 'https://gofoodbase.web.app/api';
const _kAgentMcpUrl = 'https://gofoodbase.web.app/api/mcp';

/// "Onboard with AI" (BYA — bring your AI agent): mint tenant-scoped, expiring
/// agent keys for THIS store and hand the operator a paste-ready bootstrap
/// prompt. The key's entire authority is the server-side allowlist (catalog,
/// media, limited settings); billing/payments stay staff-only.
class AgentAccessCard extends ConsumerWidget {
  const AgentAccessCard({
    super.key,
    required this.tenantId,
    required this.storeName,
    required this.slug,
  });

  final String tenantId;
  final String storeName;
  final String slug;

  String _bootstrapPrompt(String raw, DateTime? expiresAt) => '''
You are onboarding the store "$storeName" (slug: $slug) on GoFoodBase.

API base: $_kAgentApiBase
Agent key${expiresAt != null ? ' (expires ${Formatters.date(expiresAt)})' : ''}: $raw

Send it on every request as:  Authorization: Bearer $raw

START by fetching the playbook + live setup checklist:
  GET $_kAgentApiBase/agent/manifest

Follow the manifest's workflow and guardrails exactly. Draft the catalog from
the menu source I give you and confirm it with me BEFORE writing anything.
Billing, subscription and payments are platform-staff-only — never attempt
them. Stop and ask me if you get a 401 (key expired) or 403 (off-limits).

Prefer MCP? Connect instead with:
  claude mcp add --transport http gofoodbase $_kAgentMcpUrl --header "Authorization: Bearer $raw"''';

  Future<void> _mint(BuildContext context, WidgetRef ref) async {
    final nameCtrl = TextEditingController(text: 'Onboarding run');
    int ttlHours = 72;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: Text('New agent key for $storeName'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'The key works on THIS store only, through an allowlisted API '
                '(menu, images, limited settings). It expires automatically '
                'and every write it makes is audit-logged.',
                style: TextStyle(fontSize: 13, color: AppColors.charcoal600),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: nameCtrl,
                autofocus: true,
                maxLength: 60,
                decoration: const InputDecoration(
                  labelText: 'Name',
                  hintText: 'e.g. Onboarding run',
                ),
              ),
              const SizedBox(height: 4),
              DropdownButtonFormField<int>(
                initialValue: ttlHours,
                decoration: const InputDecoration(labelText: 'Expires after'),
                items: const [
                  DropdownMenuItem(value: 24, child: Text('24 hours')),
                  DropdownMenuItem(value: 72, child: Text('3 days')),
                  DropdownMenuItem(value: 168, child: Text('7 days (max)')),
                ],
                onChanged: (v) => setLocal(() => ttlHours = v ?? 72),
              ),
            ],
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.of(ctx).pop(false),
                child: const Text('Cancel')),
            FilledButton(
              onPressed: () => Navigator.of(ctx).pop(true),
              child: const Text('Mint key'),
            ),
          ],
        ),
      ),
    );
    if (ok != true || nameCtrl.text.trim().length < 2 || !context.mounted) {
      return;
    }
    try {
      final key = await ref.read(systemRepositoryProvider).mintAgentKey(
            tenantId,
            name: nameCtrl.text.trim(),
            ttlHours: ttlHours,
          );
      ref.invalidate(agentKeysProvider(tenantId));
      if (context.mounted) await _showMintedKey(context, key);
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text('Could not mint key: $e'),
            backgroundColor: AppColors.danger));
      }
    }
  }

  /// The one and only display of the raw key — with the paste-ready prompt.
  Future<void> _showMintedKey(BuildContext context, AgentKey key) {
    final raw = key.raw ?? '';
    final prompt = _bootstrapPrompt(raw, key.expiresAt);
    return showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        title: Text('Agent key "${key.name}" minted'),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Shown ONLY this once. It works on $storeName alone and '
                '${key.expiresAt != null ? 'expires ${Formatters.date(key.expiresAt!)}' : 'expires automatically'}.',
                style: const TextStyle(
                    fontSize: 13, color: AppColors.charcoal600),
              ),
              const SizedBox(height: 12),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: AppColors.cream100,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: SelectableText(
                  raw,
                  style: const TextStyle(
                      fontFamily: 'monospace', fontSize: 12.5, height: 1.4),
                ),
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  FilledButton.icon(
                    icon: const Icon(Icons.smart_toy_outlined, size: 17),
                    label: const Text('Copy bootstrap prompt'),
                    onPressed: () {
                      Clipboard.setData(ClipboardData(text: prompt));
                      ScaffoldMessenger.of(ctx).showSnackBar(const SnackBar(
                          content: Text(
                              'Prompt copied — paste it into Claude Code (or any agent)')));
                    },
                  ),
                  TextButton.icon(
                    icon: const Icon(Icons.copy_rounded, size: 16),
                    label: const Text('Copy key only'),
                    onPressed: () {
                      Clipboard.setData(ClipboardData(text: raw));
                      ScaffoldMessenger.of(ctx).showSnackBar(
                          const SnackBar(content: Text('Key copied')));
                    },
                  ),
                ],
              ),
              const SizedBox(height: 6),
              const Text(
                'The prompt tells the agent to fetch /api/agent/manifest and '
                'follow the playbook; it includes the MCP connect one-liner too.',
                style:
                    TextStyle(fontSize: 11.5, color: AppColors.charcoal500),
              ),
            ],
          ),
        ),
        actions: [
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text("I've copied it"),
          ),
        ],
      ),
    );
  }

  Future<void> _revoke(BuildContext context, WidgetRef ref, AgentKey k) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Revoke "${k.name}"?'),
        content: Text(
            'The key (${k.fingerprint}) stops working immediately. The agent '
            'using it will get 401s and stop.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('Cancel')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppColors.danger),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Revoke'),
          ),
        ],
      ),
    );
    if (ok != true || !context.mounted) return;
    try {
      await ref.read(systemRepositoryProvider).revokeAgentKey(k.id);
      ref.invalidate(agentKeysProvider(tenantId));
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('Key "${k.name}" revoked')));
      }
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text('Revoke failed: $e'),
            backgroundColor: AppColors.danger));
      }
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final keys = ref.watch(agentKeysProvider(tenantId));

    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Expanded(
                child: Text('Onboard with AI',
                    style:
                        TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
              ),
              FilledButton.icon(
                onPressed: () => _mint(context, ref),
                icon: const Icon(Icons.smart_toy_outlined, size: 18),
                label: const Text('New agent key'),
              ),
            ],
          ),
          const SizedBox(height: 4),
          const Text(
            'Bring your AI agent: mint a key scoped to this store only, paste '
            'the bootstrap prompt into Claude Code (or any agent), and it seeds '
            'the menu, photos and settings through an allowlisted, audited API. '
            'Keys expire automatically; billing and payments stay staff-only.',
            style: TextStyle(fontSize: 12.5, color: AppColors.charcoal500),
          ),
          const SizedBox(height: 12),
          AsyncValueView(
            value: keys,
            onRetry: () => ref.invalidate(agentKeysProvider(tenantId)),
            data: (list) => list.isEmpty
                ? const Padding(
                    padding: EdgeInsets.symmetric(vertical: 12),
                    child: Text('No active agent keys.',
                        style: TextStyle(color: AppColors.charcoal500)),
                  )
                : Column(
                    children: [
                      for (final k in list) ...[
                        ListTile(
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          leading:
                              const Icon(Icons.smart_toy_outlined, size: 20),
                          title: Row(
                            children: [
                              Flexible(
                                child: Text(k.name,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                        fontWeight: FontWeight.w600)),
                              ),
                              if (k.expired) ...[
                                const SizedBox(width: 6),
                                const StatusChip('EXPIRED',
                                    tone: StatusTone.warning),
                              ],
                            ],
                          ),
                          subtitle: Text(
                            '${k.fingerprint}'
                            '${k.expiresAt != null ? ' · ${k.expired ? 'expired' : 'expires'} ${Formatters.date(k.expiresAt!)}' : ''}'
                            ' · ${k.lastUsedAt != null ? 'last used ${Formatters.smartDate(k.lastUsedAt!)}' : 'never used'}',
                            style: const TextStyle(fontSize: 12),
                          ),
                          trailing: IconButton(
                            tooltip: 'Revoke',
                            icon: const Icon(Icons.delete_outline_rounded,
                                size: 19, color: AppColors.danger),
                            onPressed: () => _revoke(context, ref, k),
                          ),
                        ),
                        const Divider(height: 1),
                      ],
                    ],
                  ),
          ),
        ],
      ),
    );
  }
}
