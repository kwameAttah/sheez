#!/usr/bin/env tsx
/**
 * EMULATOR-ONLY integration test for CUSTOMER GROUP MEMBERSHIP.
 *
 * The group detail screen offers two ways for somebody to leave a group, and
 * the whole feature rests on them staying different:
 *
 *   - "Remove from group"  → drops only the label; the customer stays.
 *   - "Delete customer"    → the soft delete, which removes them from the
 *                            ENTIRE customer database, this group included.
 *
 * Pins:
 *   - list({ groupId }) returns exactly that group's members, sorted by name
 *   - it pages, and searches by name / phone within the group
 *   - removeMembers takes the label off and leaves the customer everywhere else
 *   - removeMembers is idempotent and tolerates ids that no longer exist
 *   - deleting a customer drops them from the group's member list too, and the
 *     group's count follows
 *   - restoring that customer puts them BACK in the group (the "Undo" path)
 *   - membership calls against a missing group 404
 *
 * It REFUSES to run unless FIRESTORE_EMULATOR_HOST is set, so it can never
 * touch production Firestore:
 *
 *   cd server
 *   firebase emulators:exec --only firestore --project sheez-app \
 *     'npx tsx scripts/test-customer-group-members.ts'
 */

import { tenantStorage } from '../src/lib/tenant-context.js';
import { customerService } from '../src/services/customer.service.js';
import { customerGroupService } from '../src/services/customer-group.service.js';

const TENANT = 'test-customer-group-members';

let pass = 0;
let fail = 0;

function check(name: string, cond: boolean, detail = '') {
  if (cond) {
    pass++;
    console.log(`  ✅ ${name}`);
  } else {
    fail++;
    console.log(`  ❌ ${name} ${detail}`);
  }
}

async function memberNames(groupId: string, params: Record<string, unknown> = {}) {
  const res = await customerService.list({ groupId, limit: 50, ...params });
  return res.data.map((c: { name: string }) => c.name);
}

async function groupCount(groupId: string) {
  const groups = await customerGroupService.list();
  return groups.find((g) => g.id === groupId)?._count.customers ?? -1;
}

async function run() {
  // ---- Arrange ---------------------------------------------------------
  const vip = await customerGroupService.create({ name: 'VIP', color: '#e67e3a' });
  const wholesale = await customerGroupService.create({ name: 'Wholesale' });

  const ama = await customerService.create({ name: 'Ama Owusu', phone: '0244000111' });
  const kwame = await customerService.create({ name: 'Kwame Mensah', phone: '0553617445' });
  // Stored in the international form on purpose: the same number reaches us as
  // "0201…", "+233201…" or "201…" depending on where it was typed.
  const zoe = await customerService.create({ name: 'Zoe Adjei', phone: '+233201234567' });
  const outsider = await customerService.create({ name: 'Nobody Special', phone: '0277777777' });

  await customerGroupService.addMembers(vip.id, [ama.id, kwame.id, zoe.id]);
  await customerGroupService.addMembers(wholesale.id, [kwame.id]);

  // ---- The member list --------------------------------------------------
  const members = await memberNames(vip.id);
  check('lists exactly the group members', members.length === 3 && !members.includes('Nobody Special'));
  check(
    'sorted by name',
    JSON.stringify(members) === JSON.stringify(['Ama Owusu', 'Kwame Mensah', 'Zoe Adjei']),
    JSON.stringify(members)
  );
  check('a customer can be in two groups', (await memberNames(wholesale.id)).includes('Kwame Mensah'));
  check('the group count matches the list', (await groupCount(vip.id)) === 3);

  const page2 = await customerService.list({ groupId: vip.id, page: 2, limit: 2 });
  check('pages within the group', page2.data.length === 1 && page2.data[0]?.name === 'Zoe Adjei');
  check(
    'pagination totals count members, not all customers',
    page2.pagination.total === 3 && page2.pagination.totalPages === 2,
    JSON.stringify(page2.pagination)
  );

  check('searches members by name', (await memberNames(vip.id, { search: 'kwa' })).length === 1);
  check(
    'searches members by phone as typed',
    (await memberNames(vip.id, { search: '+233201234' })).length === 1
  );
  check(
    '…and across Ghana number formats',
    (await memberNames(vip.id, { search: '0201234' })).length === 1,
    'local form must find a number stored as +233…'
  );
  check(
    'search stays inside the group',
    (await memberNames(vip.id, { search: 'Nobody' })).length === 0
  );

  // ---- Remove from group: the label goes, the customer stays -----------
  const removal = await customerGroupService.removeMembers(vip.id, [zoe.id]);
  check('removeMembers reports what it wrote', removal.removed === 1 && removal.customerCount === 2);
  check('the member list drops them', !(await memberNames(vip.id)).includes('Zoe Adjei'));
  check('the group count follows', (await groupCount(vip.id)) === 2);

  const stillLive = await customerService.getById(zoe.id);
  check('the customer is still there', stillLive.name === 'Zoe Adjei');
  check('…and still in the full customer list', (await customerService.list()).data.some((c) => c.id === zoe.id));
  check('…with the group label gone', !stillLive.groupIds.includes(vip.id));
  check('POS lookup still finds them', (await customerService.lookupByPhone('0201234567'))?.id === zoe.id);

  // Idempotent, and unknown ids don't blow up the batch.
  const again = await customerGroupService.removeMembers(vip.id, [zoe.id]);
  check('removing a non-member is a no-op', again.customerCount === 2);
  const mixed = await customerGroupService.removeMembers(vip.id, [ama.id, 'ghost-id']);
  check('an unknown id is skipped, not fatal', mixed.removed === 1 && mixed.customerCount === 1);

  // Other groups are untouched by all of this.
  check('the other group is unaffected', (await memberNames(wholesale.id)).length === 1);

  // ---- Delete customer: gone from the group AND everywhere else --------
  await customerGroupService.addMembers(vip.id, [zoe.id]); // back to Kwame + Zoe
  check('re-adding restores membership', (await memberNames(vip.id)).length === 2);

  await customerService.softDelete(kwame.id, { id: 'u1', name: 'Test Staff' });
  const afterDelete = await memberNames(vip.id);
  check('a deleted customer leaves the group list', !afterDelete.includes('Kwame Mensah'));
  check('…leaves the other group too', !(await memberNames(wholesale.id)).includes('Kwame Mensah'));
  check('…leaves the whole customer list', !(await customerService.list()).data.some((c) => c.id === kwame.id));
  check('…and the group count drops', (await groupCount(vip.id)) === 1);
  check('…while sitting in the trash', (await customerService.listDeleted()).data.some((d) => d.id === kwame.id));

  // The screen's "Undo" — a restore has to bring the labels back with it.
  const restored = await customerService.restore(kwame.id);
  check('restore returns them to the group', (await memberNames(vip.id)).includes('Kwame Mensah'));
  check('restore keeps every group label', restored.groupIds.includes(vip.id) && restored.groupIds.includes(wholesale.id));

  // ---- Guards -----------------------------------------------------------
  let missing: unknown = null;
  try {
    await customerGroupService.removeMembers('no-such-group', [ama.id]);
  } catch (err) {
    missing = err;
  }
  check('removeMembers 404s on a missing group', (missing as { statusCode?: number })?.statusCode === 404);

  // A deleted (soft-deleted) group still lists its members — the label is only
  // hidden from the picker, so nothing silently disappears mid-cleanup.
  await customerGroupService.delete(wholesale.id);
  check('a deleted group is off the list', !(await customerGroupService.list()).some((g) => g.id === wholesale.id));
  check(
    'but its members are still resolvable',
    (await memberNames(wholesale.id)).includes('Kwame Mensah')
  );

  check('the outsider was never touched', (await customerService.getById(outsider.id)).groupIds.length === 0);
}

async function main() {
  if (!process.env.FIRESTORE_EMULATOR_HOST) {
    console.error('❌ Refusing to run: FIRESTORE_EMULATOR_HOST is not set (emulator only).');
    process.exit(1);
  }
  console.log(`\nCustomer group membership test (tenant: ${TENANT})\n`);
  await tenantStorage.run({ tenantId: TENANT, tenantSlug: TENANT }, run);
  console.log(`\n${pass} passed, ${fail} failed\n`);
  process.exit(fail > 0 ? 1 : 0);
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
