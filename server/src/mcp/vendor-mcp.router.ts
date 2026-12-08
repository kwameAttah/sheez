import { timingSafeEqual } from 'crypto';
import { Router, type Request, type Response } from 'express';
import { z } from 'zod';
import { McpServer } from '@modelcontextprotocol/sdk/server/mcp.js';
import { StreamableHTTPServerTransport } from '@modelcontextprotocol/sdk/server/streamableHttp.js';
import { matchesDishQuery } from '../lib/dish-tags.js';
import {
  marketplaceService,
  parseMarketplaceItemId,
  type VendorMenuItem,
} from '../services/marketplace.service.js';
import { marketplaceOrderService } from '../services/marketplace-order.service.js';

/**
 * THE ASETENA VENDOR MCP — Sheez as a marketplace platform.
 *
 * Asetena is an AI agent on WhatsApp. A customer says "I want banku"; the agent
 * finds a vendor, shows a menu, and places an order. This endpoint is how OUR
 * stores get into that conversation: Asetena connects to it as a "platform",
 * discovers the tools below, and hands them to the model alongside its own.
 *
 * THE CONSUMER IS A MODEL, NOT A PROGRAM. That is the whole reason this is MCP
 * and not REST, and it changes what "good" means here:
 *   - a tool's DESCRIPTION is its entire interface — it is the only basis on
 *     which the model decides to call it, so it says what comes back, what to
 *     pass, and when NOT to call it;
 *   - results are small and flat, because everything returned is re-read by the
 *     model on every subsequent turn — a 200-item dump costs tokens forever;
 *   - errors are SENTENCES. "No vendor in Osu sells that — try a wider area"
 *     reaches the customer reworded; a stack trace reaches them as "something
 *     went wrong";
 *   - fewer, coarser tools beat many fine ones: every call is a round trip, and
 *     a customer is waiting on a WhatsApp message. Asetena abandons a tool call
 *     after 8 SECONDS and continues without us.
 *
 * WHICH STORES APPEAR IS NOT DECIDED HERE. Every tool goes through
 * `marketplaceService`, whose gate is a per-store, staff-only, default-OFF flag
 * (Console → Marketplace). A store is on this marketplace only because somebody
 * decided it should be — and individual dishes can be held back from it without
 * touching the shop's own catalogue.
 *
 * TWO OF THESE TOOLS ARE NOT FOR THE MODEL. `list_vendors` and `place_order`
 * are called by Asetena's own CODE (§7 of the vendor guide): the order is
 * written to Asetena's database first, and only then pushed here, so the model
 * never has to have filled anything in — and could not, since it is never shown
 * a delivery coordinate. They are still declared here because that is how
 * Asetena discovers them; its dashboard is told which one is the order tool.
 *
 * Mounted at /api/vendor-mcp — separate from /api/mcp, which is a different
 * server entirely (BYA store-onboarding agents, one `fba_` key scoped to ONE
 * store). Same stateless shape: every POST builds a fresh McpServer + transport,
 * no sessions.
 */

const router = Router();

/** Vendors per search result. Ten is plenty; more is tokens forever after. */
const MAX_VENDORS = 8;
/** Matching items shown per vendor in a search — enough to choose from. */
const MAX_ITEMS_PER_VENDOR = 6;
/** A full menu, when the customer has chosen a vendor and wants to browse. */
const MAX_MENU_ITEMS = 60;

/**
 * `list_vendors` is an IMPORT FEED, not model context — so it is barely capped.
 *
 * The other caps exist because everything a tool returns is re-read by the model
 * on every subsequent turn. This one is read by Asetena's importer, once, into a
 * database. Capping it at 60 silently truncated Shawarma Joint's 72 dishes, and
 * an item that never reaches the partner's catalogue can never be ordered — the
 * customer is simply told it does not exist. `truncated` was reported and, as
 * usual with a flag nobody asked for, not read.
 *
 * Still bounded: an unbounded response is a way to be timed out at 8 seconds.
 */
const MAX_IMPORT_MENU_ITEMS = 1000;

/**
 * The bearer token Asetena presents. Stored on their side in Google Secret
 * Manager and referenced by name, so it never sits in a database.
 *
 * Comma-separated so a token can be rotated without a window where neither the
 * old nor the new one works. NEVER falls back to a default: an unconfigured
 * server rejects everything, because a marketplace endpoint that accepts any
 * caller is worse than one that is down.
 */
function configuredTokens(): string[] {
  return (process.env.ASETENA_MCP_TOKEN ?? '')
    .split(',')
    .map((t) => t.trim())
    .filter(Boolean);
}

/** Constant-time compare, so a wrong token cannot be guessed byte by byte. */
function tokenMatches(presented: string, tokens: string[]): boolean {
  const a = Buffer.from(presented);
  return tokens.some((t) => {
    const b = Buffer.from(t);
    return a.length === b.length && timingSafeEqual(a, b);
  });
}

function buildServer(): McpServer {
  const server = new McpServer({ name: 'sheez-marketplace', version: '1.0.0' });

  /** JSON as text content — never markdown, never prose, never HTML. */
  const ok = (data: unknown) => ({
    content: [{ type: 'text' as const, text: JSON.stringify(data) }],
  });
  /**
   * A refusal the model can act on. Not `isError` — an `isError` result reads to
   * the model as "the tool broke", and "this vendor has no sushi" is a perfectly
   * successful answer that it should relay, not retry.
   */
  const refuse = (sentence: string) => ok({ error: sentence });
  /** An actual fault. Rare, and still a sentence. */
  const fail = (err: unknown) => ({
    content: [
      {
        type: 'text' as const,
        text: JSON.stringify({
          error:
            'This vendor platform had a problem answering. Continue without it and try again later.',
          detail: err instanceof Error ? err.message : String(err),
        }),
      },
    ],
    isError: true,
  });

  const guarded =
    (fn: (args: any) => Promise<unknown>) =>
    async (args: any) => {
      try {
        return (await fn(args)) as ReturnType<typeof ok>;
      } catch (err) {
        console.error('[vendor-mcp] tool failed:', err);
        return fail(err);
      }
    };

  // ── list_vendors — called by Asetena's code, not by the model ─────────────
  server.tool(
    'list_vendors',
    'Every Sheez restaurant currently available on this marketplace, with its location, delivery fee (integer pesewas), prep time and — unless you pass includeMenu=false — its menu. This is the import feed: call it to load or refresh our restaurants, not while talking to a customer. Returns an empty list if no restaurant is currently published.',
    {
      includeMenu: z
        .boolean()
        .optional()
        .describe('Include each vendor\'s menu items. Default true. Pass false for a faster location-only refresh.'),
    },
    guarded(async (args) => {
      const includeMenu = args?.includeMenu !== false;
      const rows = await marketplaceService.listDiscoverable();
      const vendors = await Promise.all(
        rows.map(async ({ tenant, config }) => {
          const summary = marketplaceService.toVendorSummary(tenant, config);
          if (!includeMenu) return summary;
          const { items, truncated } = await marketplaceService.menuForVendor(
            tenant.id,
            tenant.slug,
            { config, limit: MAX_IMPORT_MENU_ITEMS },
          );
          return { ...summary, menu: items, menuTruncated: truncated };
        }),
      );
      return ok({ vendors });
    }),
  );

  // ── search_menu_by_dish — the model's main tool ───────────────────────────
  server.tool(
    'search_menu_by_dish',
    'Find Sheez restaurants that sell a dish the customer named, together with their matching items and prices — one call, no follow-up needed to see what is on offer. Use the customer\'s own words ("banku", "jollof", "waakye"), never an id. Optionally narrow by the area they gave you. Prices are integer pesewas (7000 = GHS 70.00). Returns an empty list if nothing matches; do NOT retry with a different spelling — spelling variants are already handled.',
    {
      dish: z.string().min(1).max(80).describe('What the customer asked for, in their own words, e.g. "banku" or "fried rice".'),
      area: z
        .string()
        .max(80)
        .optional()
        .describe('Neighbourhood or city the customer named, e.g. "Osu". Omit when they have not said where they are.'),
      limit: z.number().int().min(1).max(MAX_VENDORS).optional().describe(`Maximum vendors to return. Default ${MAX_VENDORS}.`),
    },
    guarded(async (args) => {
      const dish = String(args.dish ?? '').trim();
      const wantedArea = String(args.area ?? '').trim().toLowerCase();
      const limit = Math.min(Number(args.limit) || MAX_VENDORS, MAX_VENDORS);

      let rows = await marketplaceService.listDiscoverable();
      if (!rows.length) {
        return refuse('No Sheez restaurants are published on this marketplace right now.');
      }
      if (wantedArea) {
        // Area is a HINT, not a filter that can empty the result: a vendor's
        // own service areas or town may be spelled differently from what the
        // customer said, and telling them "nobody sells banku" because of a
        // spelling is worse than showing one that is a little further away.
        const near = rows.filter(({ config }) =>
          [config.area, config.city, config.region, ...config.serviceAreas]
            .filter(Boolean)
            .some((v) => String(v).toLowerCase().includes(wantedArea) || wantedArea.includes(String(v).toLowerCase())),
        );
        if (near.length) rows = near;
      }

      // Every candidate's menu is read CONCURRENTLY. Sequentially, one slow
      // store would eat the whole 8-second budget and Asetena would abandon the
      // call — telling the customer nobody sells banku.
      const searched = await Promise.all(
        rows.map(async ({ tenant, config }) => {
          const { items } = await marketplaceService.menuForVendor(tenant.id, tenant.slug, {
            config,
            limit: 400,
          });
          const hits = items.filter((i) => matchesDishQuery(dish, i.name, i.dishTags));
          if (!hits.length) return null;
          return {
            ...marketplaceService.toVendorSummary(tenant, config),
            items: hits.slice(0, MAX_ITEMS_PER_VENDOR).map(compactItem),
            itemsTruncated: hits.length > MAX_ITEMS_PER_VENDOR,
          };
        }),
      );
      const hitsAll = searched.filter(Boolean);
      const matched = hitsAll.slice(0, limit);

      if (!matched.length) {
        return refuse(
          wantedArea
            ? `No Sheez restaurant near ${args.area} is selling "${dish}" right now. Try a wider area or a different dish.`
            : `No Sheez restaurant is selling "${dish}" right now. Try a different dish.`,
        );
      }
      // `truncated` means "we cut the list", not "other vendors exist" — a
      // vendor that simply doesn't sell the dish is not something we withheld.
      return ok({ vendors: matched, truncated: hitsAll.length > matched.length });
    }),
  );

  // ── get_vendor_menu ───────────────────────────────────────────────────────
  server.tool(
    'get_vendor_menu',
    'The full menu of ONE Sheez restaurant, for a customer who has already chosen where to order from. Prefer search_menu_by_dish when they have named a dish but not a restaurant — it answers both questions in one call. Prices are integer pesewas. Returns an error sentence if that restaurant is no longer available.',
    {
      vendorId: z.string().min(1).max(120).describe('The vendor id exactly as returned by search_menu_by_dish or list_vendors.'),
      limit: z.number().int().min(1).max(MAX_MENU_ITEMS).optional().describe(`Maximum items. Default ${MAX_MENU_ITEMS}; the list flags truncation.`),
    },
    guarded(async (args) => {
      const vendorId = String(args.vendorId ?? '').trim();
      const row = await marketplaceService.getDiscoverableVendor(vendorId);
      if (!row) {
        return refuse('That restaurant is not available right now. Search again for another one.');
      }
      const { items, truncated } = await marketplaceService.menuForVendor(
        row.tenant.id,
        row.tenant.slug,
        { config: row.config, limit: Math.min(Number(args.limit) || MAX_MENU_ITEMS, MAX_MENU_ITEMS) },
      );
      if (!items.length) {
        return refuse(`${row.tenant.name} has nothing on its menu right now. Try another restaurant.`);
      }
      return ok({
        vendor: marketplaceService.toVendorSummary(row.tenant, row.config),
        items: items.map(compactItem),
        truncated,
      });
    }),
  );

  // ── check_item_availability ───────────────────────────────────────────────
  server.tool(
    'check_item_availability',
    'Confirm that specific menu items can still be ordered, just before you commit the customer to them. Pass the item ids you were given. Each result says whether it is available and what it costs now (integer pesewas) — a price may have changed since the menu was fetched. An item missing from the result is no longer sold at all.',
    {
      itemIds: z
        .array(z.string().min(1).max(160))
        .min(1)
        .max(20)
        .describe('Menu item ids exactly as returned by the search or menu tools.'),
    },
    guarded(async (args) => {
      const itemIds: string[] = (args.itemIds ?? []).map((i: unknown) => String(i));
      // Group by vendor so one menu read answers every item from that vendor.
      const byVendor = new Map<string, string[]>();
      for (const id of itemIds) {
        const parsed = parseMarketplaceItemId(id);
        if (!parsed) continue;
        byVendor.set(parsed.tenantId, [...(byVendor.get(parsed.tenantId) ?? []), id]);
      }
      if (!byVendor.size) {
        return refuse('Those item ids are not from this platform. Fetch the menu again and use the ids it returns.');
      }

      const perVendor = await Promise.all(
        [...byVendor].map(async ([vendorId, ids]) => {
          const row = await marketplaceService.getDiscoverableVendor(vendorId);
          if (!row) {
            return ids.map((id) => ({
              id,
              isAvailable: false,
              reason: 'This restaurant is not taking orders right now.',
            }));
          }
          const { items } = await marketplaceService.menuForVendor(row.tenant.id, row.tenant.slug, {
            config: row.config,
            limit: 5000,
          });
          const byId = new Map(items.map((i) => [i.id, i]));
          return ids.map((id) => {
            const item = byId.get(id);
            if (!item) {
              // Covers sold-off, deactivated AND staff-hidden items alike: the
              // reason is deliberately the same, because "the platform has
              // hidden this from you" is not a thing to tell a customer.
              return { id, isAvailable: false, reason: 'This restaurant is no longer selling that item.' };
            }
            return {
              id,
              name: item.name,
              isAvailable: item.isAvailable,
              pricePesewas: item.pricePesewas,
              ...(item.isAvailable ? {} : { reason: 'Sold out for today.' }),
            };
          });
        }),
      );
      return ok({ items: perVendor.flat() });
    }),
  );

  // ── place_order — called by Asetena's code, not by the model ──────────────
  // ── get_order_status ──────────────────────────────────────────────────────
  // The pull half of fulfilment. A partner that cannot take our push, or missed
  // one, asks here instead and gets the same answer the push would have carried.
  server.tool(
    'get_order_status',
    'Where an order you placed has got to: whether the shop has confirmed it, whether it is being cooked, and whether it has left. Ask with the same externalId you placed it under. Answers with this shop\'s own status words. `kitchenStatus` is absent when the shop runs no kitchen display, which means the counter is driving the order directly rather than that nothing has started. This is a read: it never changes an order.',
    {
      externalId: z.string().min(1).max(200).describe('The id you placed the order under. The same value every time.'),
      vendorId: z.string().min(1).max(120).optional().describe('The restaurant, if you have it. Optional, and worth passing: it turns a search into a single read.'),
    },
    guarded(async (args) => {
      const found = await marketplaceOrderService.status(
        String(args.externalId ?? ''),
        args.vendorId ? String(args.vendorId) : undefined,
      );
      if (!found.found) {
        return refuse('No order was placed here under that id. Check the externalId you sent when placing it.');
      }
      return ok(found);
    }),
  );

  // EVERY OPTIONAL FIELD BELOW IS `.nullish()`, NOT `.optional()`.
  //
  // The order payload is written by a program, and §7 of the vendor guide
  // documents its absent fields as explicit NULLS — `"area": null`,
  // `"point": null`, `deliveryNote` "free text or null". Zod's `.optional()`
  // accepts `undefined` and REJECTS `null`, so a spec-compliant payload failed
  // validation inside the MCP SDK, which answers `isError` WITHOUT ever calling
  // the handler. Nothing reached `place()`, so nothing was logged, and the
  // partner saw only "the vendor reported an error" (2026-08-11: orders
  // ASE-73HD, ASE-UTS2, ASE-YX3H all died here).
  //
  // A write tool called from code should be forgiving about absence and strict
  // about meaning. Keep new fields nullish.
  server.tool(
    'place_order',
    'PLACES A REAL ORDER with a Sheez restaurant — food is cooked and a rider is sent. Called by Asetena server-side after the order is written to Asetena; it is not a simulation and must not be called to check anything. Idempotent on externalId: calling it twice with the same id returns the FIRST order rather than placing a second. Prices are re-checked against the restaurant\'s live menu, so the returned totals are what the customer will actually pay; a changed price is reported, not rejected.',
    {
      externalId: z.string().min(1).max(200).describe("Asetena's order id. The idempotency key — the same value on every retry of the same order."),
      vendorId: z.string().min(1).max(120).nullish().describe('The restaurant to order from. Optional only because it can be recovered from the item ids.'),
      code: z.string().max(40).nullish().describe('Short code the customer can quote, e.g. ASE-7QK2. Shown to the shop.'),
      source: z.string().max(60).nullish().describe('Where the order came from, e.g. "asetena-whatsapp".'),
      customerProfileId: z.string().max(120).nullish().describe("The customer's Asetena profile id. Used to keep their order history together, and to recognise a returning customer."),
      customerName: z.string().max(120).nullish().describe('Flat alias for `customer.name`.'),
      customerPhone: z.string().max(40).nullish().describe('Flat alias for `customer.phone`.'),
      // The guide's §7 payload nests this as `customer: { profileId, name, phone }`,
      // which is also what Asetena actually sends. Accepting only the flat form
      // silently dropped it — every repeat WhatsApp customer became a fresh guest
      // record instead of accumulating their history.
      customer: z
        .object({
          profileId: z.string().max(120).nullish(),
          name: z.string().max(120).nullish(),
          phone: z.string().max(40).nullish(),
        })
        .nullish()
        .describe(
          "The customer, as `{ profileId, name, phone }`. **`name` and `phone` are required** — this platform's restaurants deliver by motorbike and the rider has to be able to ring the customer and ask for them by name. Turn on `customer.name` and `customer.phone` for these sellers (§8); an order without both is refused with a sentence explaining what to ask for.",
        ),
      items: z
        .array(
          z.object({
            menuItemId: z.string().min(1).max(160).describe('Item id from the menu.'),
            quantity: z.number().int().min(1).max(99).describe('How many.'),
            name: z.string().max(200).nullish().describe('What it was called when quoted; for the audit trail only.'),
            unitPricePesewas: z.number().int().min(0).nullish().describe('What the customer was quoted. Recorded, but the restaurant\'s live price is what is charged.'),
          }),
        )
        .min(1)
        .max(40),
      deliveryNote: z.string().max(500).nullish().describe('Free text from the customer, e.g. "blue gate, ask for Ama".'),
      delivery: z
        .object({
          label: z.string().max(160).nullish().describe('What the customer was told, verbatim.'),
          area: z.string().max(80).nullish(),
          region: z.string().max(80).nullish(),
          point: z.object({ lat: z.number(), lng: z.number() }).nullish(),
          source: z.string().max(20).nullish(),
        })
        .nullish()
        .describe('Where to deliver. Often absent — a customer can order without naming an area; the order is still accepted.'),
      totals: z
        .object({
          totalPesewas: z.number().int().min(0).nullish(),
          deliveryFeePesewas: z.number().int().min(0).nullish(),
        })
        .nullish()
        .describe('What Asetena quoted. Compared against our live prices and reported back if they differ.'),
      idempotencyKey: z.string().max(200).nullish().describe('Alias for externalId, accepted for convenience.'),
    },
    guarded(async (args) => {
      const outcome = await marketplaceOrderService.place({
        externalId: String(args.externalId ?? ''),
        idempotencyKey: args.idempotencyKey ? String(args.idempotencyKey) : undefined,
        vendorId: args.vendorId ? String(args.vendorId) : undefined,
        code: args.code ?? null,
        source: args.source ?? null,
        // Either shape: the nested `customer` block of the guide's payload, or
        // the flat fields. Nested first — that is what is actually sent.
        customerProfileId: args.customer?.profileId ?? args.customerProfileId ?? null,
        customerName: args.customer?.name ?? args.customerName ?? null,
        customerPhone: args.customer?.phone ?? args.customerPhone ?? null,
        items: (args.items ?? []).map((i: any) => ({
          menuItemId: String(i.menuItemId),
          quantity: Number(i.quantity),
          name: i.name,
          unitPricePesewas: i.unitPricePesewas,
        })),
        deliveryNote: args.deliveryNote ?? null,
        delivery: args.delivery ?? null,
        totals: args.totals ?? null,
      });
      if (!outcome.accepted) {
        return ok({ error: outcome.error, ...(outcome.retryable ? { retryable: true } : {}) });
      }
      return ok({ ...outcome.order, ...(outcome.duplicate ? { duplicate: true } : {}) });
    }),
  );

  return server;
}

/** The item shape the model re-reads every turn. Nothing it cannot use. */
function compactItem(item: VendorMenuItem) {
  return {
    id: item.id,
    name: item.name,
    pricePesewas: item.pricePesewas,
    isAvailable: item.isAvailable,
    dishTags: item.dishTags,
    ...(item.imageUrl ? { imageUrl: item.imageUrl } : {}),
  };
}

// POST /api/vendor-mcp — one stateless JSON-RPC exchange per request.
router.post('/', async (req: Request, res: Response) => {
  const tokens = configuredTokens();
  const header = req.headers.authorization ?? '';
  const presented = header.startsWith('Bearer ') ? header.slice('Bearer '.length).trim() : '';

  // A bad token is a 401, never a 200 with an empty list: the agent cannot tell
  // "not authorised" from "nothing available", and would tell the customer this
  // platform has no restaurants.
  if (!tokens.length) {
    console.error('[vendor-mcp] ASETENA_MCP_TOKEN is not set — every request is rejected');
    res.status(401).json({
      jsonrpc: '2.0',
      error: { code: -32001, message: 'This marketplace endpoint is not configured for any partner yet.' },
      id: null,
    });
    return;
  }
  if (!presented || !tokenMatches(presented, tokens)) {
    res.status(401).json({
      jsonrpc: '2.0',
      error: { code: -32001, message: 'Invalid or missing token (Authorization: Bearer …).' },
      id: null,
    });
    return;
  }

  const server = buildServer();
  const transport = new StreamableHTTPServerTransport({
    sessionIdGenerator: undefined,
    enableJsonResponse: true,
  });
  res.on('close', () => {
    void transport.close();
    void server.close();
  });
  try {
    await server.connect(transport);
    await transport.handleRequest(req, res, req.body);
  } catch (err) {
    console.error('[vendor-mcp] request failed:', err);
    if (!res.headersSent) {
      res.status(500).json({
        jsonrpc: '2.0',
        error: { code: -32603, message: 'Internal server error' },
        id: null,
      });
    }
  }
});

// Stateless server: no SSE stream to GET, no session to DELETE.
const methodNotAllowed = (_req: Request, res: Response) => {
  res.status(405).json({
    jsonrpc: '2.0',
    error: { code: -32000, message: 'Method not allowed — POST JSON-RPC only (stateless).' },
    id: null,
  });
};
router.get('/', methodNotAllowed);
router.delete('/', methodNotAllowed);

export default router;
