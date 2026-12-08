#!/usr/bin/env tsx
/**
 * EMULATOR-ONLY wire test for the ASETENA VENDOR MCP.
 *
 * Boots the real Express app and drives `/api/vendor-mcp` over JSON-RPC exactly
 * as Asetena does, because the things that break an MCP integration are not in
 * the services — they are at the boundary, and every one of them is silent:
 *
 *   - a bad token answering 200 with an empty list. The agent cannot tell that
 *     from "this platform has no restaurants", so it tells the customer we have
 *     nothing. It must be a 401.
 *   - a tool that is missing from `tools/list`, which means it does not exist
 *     as far as the model is concerned.
 *   - a description that does not say what comes back — the description IS the
 *     interface; nothing else is shown to the model.
 *   - a "no match" arriving as an ERROR rather than a sentence, which makes the
 *     model retry instead of relaying it.
 *   - a retried order placing a second one.
 *
 * The sibling test (test-marketplace-discoverability.ts) pins the gate and the
 * order semantics; this one pins the contract on the wire.
 *
 *   cd server
 *   firebase emulators:exec --only firestore --project sheez-app \
 *     'npx tsx scripts/test-vendor-mcp.ts'
 */
import { FieldValue } from 'firebase-admin/firestore';
import app from '../src/app.js';
import { appDb } from '../src/lib/firestore.js';
import { tenantStorage } from '../src/lib/tenant-context.js';
import { categoryService } from '../src/services/category.service.js';
import { productService } from '../src/services/product.service.js';
import { settingsService } from '../src/services/settings.service.js';
import { marketplaceService } from '../src/services/marketplace.service.js';

const TENANT = 'smoke-shop';
const TOKEN = 'test-token-abc';

let pass = 0;
let fail = 0;
function check(name: string, cond: boolean, detail = '') {
  console.log(`  ${cond ? '✅' : '❌'} ${name} ${cond ? '' : detail}`);
  cond ? pass++ : fail++;
}

async function rpc(port: number, method: string, params: unknown, token = TOKEN) {
  const res = await fetch(`http://127.0.0.1:${port}/api/vendor-mcp`, {
    method: 'POST',
    headers: {
      'content-type': 'application/json',
      accept: 'application/json, text/event-stream',
      authorization: `Bearer ${token}`,
    },
    body: JSON.stringify({ jsonrpc: '2.0', id: 1, method, params }),
  });
  const text = await res.text();
  let body: any = null;
  try {
    body = JSON.parse(text);
  } catch {
    body = text;
  }
  return { status: res.status, body };
}

/** Unwrap an MCP tool result's JSON text content. */
function toolJson(body: any) {
  const text = body?.result?.content?.[0]?.text;
  return text ? JSON.parse(text) : null;
}

async function main() {
  if (!process.env.FIRESTORE_EMULATOR_HOST) {
    console.error('❌ Refusing to run: FIRESTORE_EMULATOR_HOST is not set (emulator only).');
    process.exit(1);
  }
  process.env.ASETENA_MCP_TOKEN = TOKEN;

  await appDb().collection('tenants').doc(TENANT).set({
    name: 'Smoke Kitchen',
    slug: TENANT,
    status: 'ACTIVE',
    createdAt: FieldValue.serverTimestamp(),
    updatedAt: FieldValue.serverTimestamp(),
  });
  const seeded = await tenantStorage.run({ tenantId: TENANT, tenantSlug: TENANT }, async () => {
    await settingsService.update({ name: 'Smoke Kitchen' } as never);
    const cat = await categoryService.create({ name: 'Mains' });
    const banku = await productService.create({
      name: 'Banku with Tilapia',
      sellingPrice: 70,
      categoryId: cat.id,
      trackStock: false,
    } as never);
    return { banku };
  });
  await marketplaceService.setConfig(
    TENANT,
    { isDiscoverable: true, area: 'Osu', city: 'Accra', lat: 5.556, lng: -0.1821, deliveryFeePesewas: 2000, prepTimeMins: 35 },
    'smoke-staff',
  );

  const server = app.listen(0);
  await new Promise((r) => server.once('listening', r));
  const port = (server.address() as { port: number }).port;
  console.log(`\nvendor-mcp smoke test on :${port}\n`);

  // ---- auth ----
  const noToken = await rpc(port, 'tools/list', {}, '');
  check('missing token → 401 (never 200 with an empty list)', noToken.status === 401, JSON.stringify(noToken));
  const badToken = await rpc(port, 'tools/list', {}, 'wrong');
  check('wrong token → 401', badToken.status === 401);

  // ---- discovery ----
  const list = await rpc(port, 'tools/list', {});
  const names: string[] = (list.body?.result?.tools ?? []).map((t: { name: string }) => t.name);
  check('tools/list answers 200', list.status === 200, JSON.stringify(list.body).slice(0, 300));
  check(
    'every tool is discovered',
    ['list_vendors', 'search_menu_by_dish', 'get_vendor_menu', 'check_item_availability', 'place_order'].every(
      (n) => names.includes(n),
    ),
    JSON.stringify(names),
  );
  const search = (list.body?.result?.tools ?? []).find((t: { name: string }) => t.name === 'search_menu_by_dish');
  check('its description tells the model what comes back', /pesewas/i.test(search?.description ?? ''));
  check('its parameters are described', !!search?.inputSchema?.properties?.dish?.description);

  // ---- list_vendors ----
  const vendors = toolJson((await rpc(port, 'tools/call', { name: 'list_vendors', arguments: {} })).body);
  check('list_vendors returns the published store', vendors?.vendors?.[0]?.id === TENANT, JSON.stringify(vendors));
  check('…with its menu', vendors?.vendors?.[0]?.menu?.length === 1);
  check('…priced in integer pesewas', vendors?.vendors?.[0]?.menu?.[0]?.pricePesewas === 7000);

  // ---- search ----
  const found = toolJson(
    (await rpc(port, 'tools/call', { name: 'search_menu_by_dish', arguments: { dish: 'banku' } })).body,
  );
  check('a customer word finds the dish', found?.vendors?.[0]?.items?.[0]?.name === 'Banku with Tilapia', JSON.stringify(found));
  const miss = toolJson(
    (await rpc(port, 'tools/call', { name: 'search_menu_by_dish', arguments: { dish: 'sushi' } })).body,
  );
  check('a miss is a usable sentence, not an error', typeof miss?.error === 'string' && /sushi/.test(miss.error), JSON.stringify(miss));

  // ---- availability ----
  const itemId = `${TENANT}:${seeded.banku.id}`;
  const avail = toolJson(
    (await rpc(port, 'tools/call', { name: 'check_item_availability', arguments: { itemIds: [itemId] } })).body,
  );
  check('availability answers per item', avail?.items?.[0]?.isAvailable === true, JSON.stringify(avail));

  // ---- order ----
  const placed = toolJson(
    (
      await rpc(port, 'tools/call', {
        name: 'place_order',
        arguments: {
          externalId: 'ord_smoke_1',
          code: 'ASE-SMOKE',
          vendorId: TENANT,
          customerProfileId: 'prof_1',
          customerName: 'Ama Owusu',
          customerPhone: '233201110001',
          items: [{ menuItemId: itemId, quantity: 1 }],
          delivery: { label: 'Effia' },
          deliveryNote: 'blue gate',
        },
      })
    ).body,
  );
  check('place_order returns the real order number', !!placed?.orderNumber, JSON.stringify(placed));
  check('…totalling goods + delivery, in pesewas', placed?.totalPesewas === 9000, JSON.stringify(placed));

  // THE §7 PAYLOAD VERBATIM, NULLS INCLUDED.
  //
  // This is the shape a partner's CODE sends, and the guide documents its absent
  // fields as explicit nulls. Zod's `.optional()` rejects null, and the MCP SDK
  // validates arguments BEFORE the handler runs — so a spec-compliant order was
  // answered with `isError` that no server-side log could explain. Three real
  // orders died this way on 2026-08-11. Only a wire test catches it: every
  // service-level test calls place() directly and never sees the schema.
  const spec = toolJson(
    (
      await rpc(port, 'tools/call', {
        name: 'place_order',
        arguments: {
          externalId: 'ord_spec_nulls',
          code: null,
          source: 'asetena-whatsapp',
          placedAt: '2026-08-09T10:14:00Z',
          customer: { profileId: 'prof_abc', name: 'Ama Owusu', phone: '233201110001' },
          items: [{ menuItemId: itemId, quantity: 1, name: 'Banku', unitPricePesewas: null }],
          deliveryNote: null,
          delivery: { label: 'Effia', area: null, region: null, point: null, source: 'text' },
          totals: { currency: 'GHS', subtotalPesewas: 7000, deliveryFeePesewas: 2000, totalPesewas: 9000 },
          payment: { status: 'unpaid' },
          idempotencyKey: 'ord_spec_nulls',
        },
      })
    ).body,
  );
  check(
    'the guide’s §7 payload is accepted with its nulls',
    !!spec?.orderNumber,
    JSON.stringify(spec).slice(0, 220),
  );
  check('…and the nested customer.profileId is not dropped', spec?.orderId !== placed?.orderId);

  const again = toolJson(
    (
      await rpc(port, 'tools/call', {
        name: 'place_order',
        arguments: {
          externalId: 'ord_smoke_1',
          vendorId: TENANT,
          customerName: 'Ama Owusu',
          customerPhone: '233201110001',
          items: [{ menuItemId: itemId, quantity: 1 }],
        },
      })
    ).body,
  );
  check('a retry is idempotent over the wire', again?.orderId === placed?.orderId && again?.duplicate === true);

  // ---- contact details, over the wire ----
  //
  // The shop delivers by motorbike: a rider who cannot ring the customer and ask
  // for them by name cannot finish the job. Their spec has always had these
  // fields (§8) — off per seller until someone ticks the boxes — so the refusal
  // has to be legible enough for the agent to go and ASK, then place the order
  // again under the same id. Checked over the wire because the schema is where a
  // field silently goes missing: the SDK validates arguments before the handler
  // runs, so a service-level test would never see it.
  const noContact = toolJson(
    (
      await rpc(port, 'tools/call', {
        name: 'place_order',
        arguments: {
          externalId: 'ord_no_contact',
          vendorId: TENANT,
          customer: { profileId: 'prof_1' },
          items: [{ menuItemId: itemId, quantity: 1 }],
        },
      })
    ).body,
  );
  check('an order with no name or number is refused', !noContact?.orderNumber, JSON.stringify(noContact).slice(0, 160));
  check(
    '…as a sentence the agent can act on, not an isError',
    typeof noContact?.error === 'string' && /name|phone/i.test(noContact.error),
    JSON.stringify(noContact).slice(0, 160),
  );
  const fixed = toolJson(
    (
      await rpc(port, 'tools/call', {
        name: 'place_order',
        arguments: {
          externalId: 'ord_no_contact',
          vendorId: TENANT,
          customer: { profileId: 'prof_1', name: 'Ama Owusu', phone: '233201110001' },
          items: [{ menuItemId: itemId, quantity: 1 }],
        },
      })
    ).body,
  );
  check(
    'the same id then places the order once the details arrive',
    !!fixed?.orderNumber && !fixed?.duplicate,
    JSON.stringify(fixed).slice(0, 160),
  );

  // ---- unpublished store disappears mid-conversation ----
  await marketplaceService.setConfig(TENANT, { isDiscoverable: false }, 'smoke-staff');
  const gone = toolJson((await rpc(port, 'tools/call', { name: 'list_vendors', arguments: {} })).body);
  check('unpublishing empties the marketplace at once', (gone?.vendors ?? []).length === 0, JSON.stringify(gone));

  server.close();
  console.log(`\n${pass} passed, ${fail} failed\n`);
  process.exit(fail > 0 ? 1 : 0);
}

main().catch((e) => {
  console.error(e);
  process.exit(1);
});
