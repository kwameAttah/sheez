import { Router, type Request, type Response } from 'express';
import { z } from 'zod';
import { McpServer } from '@modelcontextprotocol/sdk/server/mcp.js';
import { StreamableHTTPServerTransport } from '@modelcontextprotocol/sdk/server/streamableHttp.js';
import { appDb } from '../lib/firestore.js';
import { getTenantRoot, tenantStorage } from '../lib/tenant-context.js';
import { agentKeyService } from '../services/agent-key.service.js';
import { agentRateLimitExceeded } from '../middleware/agentAuth.js';
import { AGENT_GUARDRAILS, AGENT_WORKFLOW } from './agent-playbook.js';
import { setupStatusService } from '../services/setup-status.service.js';
import { categoryService } from '../services/category.service.js';
import { productService } from '../services/product.service.js';
import { settingsService } from '../services/settings.service.js';
import { mediaService } from '../services/media.service.js';
import { auditService as platformAuditService } from '../services/super-admin/audit.service.js';
import { auditService as tenantAuditService } from '../services/audit.service.js';

/**
 * Remote MCP endpoint for BYA onboarding agents — the same authority as the
 * REST agent surface (an fba_ key bound to ONE store), expressed as MCP tools
 * so agents can connect with:
 *
 *   claude mcp add --transport http sheez https://sheez-app.web.app/api/mcp \
 *     --header "Authorization: Bearer fba_…"
 *
 * Mounted at /api/mcp (app.ts, BEFORE the /api router) so the existing hosting
 * rewrite (/api/** → Cloud Run) reaches it with no extra config. STATELESS:
 * every POST builds a fresh McpServer + transport pair (no sessions), auth is
 * the same agentKeyService.verify the middleware uses, and every tool handler
 * runs inside tenantStorage.run for the KEY's tenant — getBranchId() falls
 * back to 'main', so no branch resolution is needed. Tools call the same
 * services as the REST endpoints; they add no authority the REST allowlist
 * doesn't grant.
 */

const router = Router();

interface AgentKeyIdentity {
  id: string;
  name: string;
  tenantId: string;
  tenantSlug: string;
  expiresAt: Date;
}

const MAX_IMAGE_BYTES = 7 * 1024 * 1024; // decoded; express.json caps the raw body at 10mb anyway

const IMAGE_MIME_BY_EXT: Record<string, string> = {
  png: 'image/png',
  jpg: 'image/jpeg',
  jpeg: 'image/jpeg',
  webp: 'image/webp',
  gif: 'image/gif',
};

function auditToolCall(key: AgentKeyIdentity, tool: string, details: Record<string, unknown>) {
  // Platform trail (fire-and-forget, never throws).
  platformAuditService.logSystemEvent({
    category: 'AGENT',
    action: `mcp:${tool}`,
    actorId: `agent:${key.id}`,
    tenantId: key.tenantId,
    newValue: { keyName: key.name, ...details },
  });
  // Tenant trail — the same audit_logs rows auditTrail writes for REST calls.
  try {
    void tenantAuditService.log(
      {
        userId: `agent:${key.id}`,
        userName: `AI agent (${key.name})`,
        action: tool.toUpperCase(),
        category: 'AGENT',
        entityId: null,
        ipAddress: null,
        details,
      },
      getTenantRoot(),
    );
  } catch {
    // Audit must never block a tool call.
  }
}

function buildServer(key: AgentKeyIdentity): McpServer {
  const server = new McpServer({ name: 'sheez-onboarding', version: '1.0.0' });

  const ok = (data: unknown) => ({
    content: [{ type: 'text' as const, text: JSON.stringify(data, null, 2) }],
  });
  const fail = (err: unknown) => ({
    content: [
      {
        type: 'text' as const,
        text: `ERROR: ${err instanceof Error ? err.message : String(err)}`,
      },
    ],
    isError: true,
  });
  /** Run a tool body inside the key's tenant context with uniform error shape. */
  const guarded =
    (fn: (args: any) => Promise<unknown>) =>
    (args: any): Promise<{ content: Array<{ type: 'text'; text: string }>; isError?: boolean }> =>
      tenantStorage.run({ tenantId: key.tenantId, tenantSlug: key.tenantSlug }, async () => {
        try {
          return ok(await fn(args));
        } catch (err) {
          return fail(err);
        }
      });

  server.tool(
    'get_manifest',
    'The onboarding playbook: who this store is, the live setup checklist, the workflow to follow and the guardrails. Call this FIRST.',
    {},
    guarded(async () => {
      const root = appDb().collection('tenants').doc(key.tenantId);
      const [tenantSnap, settingsSnap, setup] = await Promise.all([
        root.get(),
        root.collection('settings').doc('store').get(),
        setupStatusService.compute(key.tenantId),
      ]);
      const tenant = (tenantSnap.data() ?? {}) as { name?: string; slug?: string };
      const settings = (settingsSnap.data() ?? {}) as {
        name?: string;
        currency?: string;
        currencySymbol?: string;
      };
      return {
        store: {
          tenantId: key.tenantId,
          slug: tenant.slug ?? key.tenantSlug,
          name: settings.name ?? tenant.name ?? null,
          currency: settings.currency ?? 'GHS',
          currencySymbol: settings.currencySymbol ?? 'GH₵',
        },
        agent: { keyName: key.name, keyExpiresAt: key.expiresAt.toISOString() },
        setup,
        workflow: AGENT_WORKFLOW,
        guardrails: AGENT_GUARDRAILS,
        note: 'The MCP tools on this connection are the full surface — there is nothing else to discover.',
      };
    }),
  );

  server.tool(
    'get_setup_status',
    "The store's onboarding checklist. You are done when every required item is done except audience=staff ones (those are platform-staff-only).",
    {},
    guarded(() => setupStatusService.compute(key.tenantId)),
  );

  server.tool(
    'list_categories',
    'List menu categories (products reference categoryId).',
    {},
    guarded(() => categoryService.list()),
  );

  server.tool(
    'create_category',
    'Create a menu category. Create categories BEFORE the products that reference them.',
    {
      name: z.string().min(1).max(120),
      description: z.string().max(500).optional(),
      color: z.string().max(20).optional(),
      sortOrder: z.number().int().min(0).optional(),
    },
    guarded(async (args) => {
      const created = await categoryService.create(args);
      auditToolCall(key, 'create_category', { name: args.name });
      return created;
    }),
  );

  server.tool(
    'list_products',
    'List products. Use search/page/limit to page through.',
    {
      search: z.string().optional(),
      page: z.number().int().min(1).optional(),
      limit: z.number().int().min(1).max(100).optional(),
    },
    guarded((args) => productService.list(args)),
  );

  server.tool(
    'create_product',
    'Create one product. sellingPrice is a DECIMAL in the store currency (45 = GH₵45.00). Never invent a price that was not in the source material.',
    {
      name: z.string().min(1).max(200),
      sellingPrice: z.number().min(0),
      costPrice: z.number().min(0).optional(),
      categoryId: z.string().optional(),
      description: z.string().max(1000).optional(),
      sku: z.string().max(60).optional(),
      quantity: z.number().int().min(0).optional(),
      minStock: z.number().int().min(0).optional(),
      trackStock: z.boolean().optional(),
    },
    guarded(async (args) => {
      const created = await productService.create(args);
      auditToolCall(key, 'create_product', { name: args.name, sellingPrice: args.sellingPrice });
      return created;
    }),
  );

  server.tool(
    'bulk_import_products',
    'Create many products at once. categoryName is matched to an EXISTING category by name (create categories first). Returns per-row errors for rows that failed.',
    {
      products: z
        .array(
          z.object({
            name: z.string().min(1),
            sellingPrice: z.number().min(0),
            costPrice: z.number().min(0).optional(),
            description: z.string().optional(),
            sku: z.string().optional(),
            barcode: z.string().optional(),
            categoryName: z.string().optional(),
            quantity: z.number().int().min(0).optional(),
            minStock: z.number().int().min(0).optional(),
          }),
        )
        .min(1)
        .max(500),
    },
    guarded(async (args) => {
      const rows = (args.products as Array<Record<string, unknown>>).map((p, i) => ({
        row: i + 1,
        name: p.name as string,
        sku: p.sku as string | undefined,
        barcode: p.barcode as string | undefined,
        description: p.description as string | undefined,
        costPrice: p.costPrice !== undefined ? String(p.costPrice) : undefined,
        sellingPrice: String(p.sellingPrice),
        quantity: p.quantity !== undefined ? String(p.quantity) : undefined,
        minStock: p.minStock !== undefined ? String(p.minStock) : undefined,
        categoryName: p.categoryName as string | undefined,
      }));
      const result = await productService.bulkCreate(rows);
      auditToolCall(key, 'bulk_import_products', { count: rows.length });
      return result;
    }),
  );

  server.tool(
    'upload_product_image',
    'Upload an image (base64) to the media library and attach it to a product. Prefer ≤1MB images; hard cap 7MB.',
    {
      productId: z.string().min(1),
      imageBase64: z.string().min(1).describe('Raw base64 or a data: URL'),
      filename: z.string().min(1).max(200).describe('e.g. mango-smoothie.jpg — extension decides the mime type'),
      alt: z.string().max(200).optional(),
    },
    guarded(async (args) => {
      const ext = (args.filename as string).split('.').pop()?.toLowerCase() ?? '';
      const mimetype = IMAGE_MIME_BY_EXT[ext];
      if (!mimetype) {
        throw new Error(`Only image files are allowed (${Object.keys(IMAGE_MIME_BY_EXT).join(', ')})`);
      }
      const b64 = String(args.imageBase64).replace(/^data:[^;]+;base64,/, '');
      const buffer = Buffer.from(b64, 'base64');
      if (!buffer.length) throw new Error('imageBase64 did not decode to any bytes');
      if (buffer.length > MAX_IMAGE_BYTES) {
        throw new Error(`Image is ${(buffer.length / 1048576).toFixed(1)}MB — the cap is 7MB. Compress and retry.`);
      }
      const file = {
        fieldname: 'file',
        originalname: args.filename as string,
        encoding: '7bit',
        mimetype,
        buffer,
        size: buffer.length,
      } as unknown as Express.Multer.File;

      const media = await mediaService.upload(file, `agent:${key.id}`, {
        folder: 'products',
        alt: args.alt as string | undefined,
      });
      const product = await productService.update(args.productId as string, { image: media.url });
      auditToolCall(key, 'upload_product_image', { productId: args.productId, url: media.url });
      return { media, product };
    }),
  );

  server.tool(
    'update_store_settings',
    'Polish the store identity/receipt. ONLY these keys exist here — payments, modules and everything else are platform-staff-only.',
    {
      name: z.string().min(1).max(200).optional(),
      address: z.string().max(500).optional(),
      phone: z.string().max(40).optional(),
      email: z.string().email().optional(),
      receiptHeader: z.string().max(300).optional(),
      receiptFooter: z.string().max(300).optional(),
      taxRate: z.number().min(0).max(100).optional(),
      taxEnabled: z.boolean().optional(),
    },
    guarded(async (args) => {
      const updated = await settingsService.update(args);
      auditToolCall(key, 'update_store_settings', { keys: Object.keys(args) });
      return updated;
    }),
  );

  server.tool(
    'set_store_logo',
    'Set the store logo from a base64 data URL (data:image/png;base64,…).',
    { logoBase64DataUrl: z.string().min(1) },
    guarded(async (args) => {
      const updated = await settingsService.uploadLogo(
        args.logoBase64DataUrl as string,
        `agent:${key.id}`,
      );
      auditToolCall(key, 'set_store_logo', {});
      return updated;
    }),
  );

  return server;
}

// POST /api/mcp — one stateless JSON-RPC exchange per request.
router.post('/', async (req: Request, res: Response) => {
  const header = req.headers.authorization ?? '';
  const raw = header.startsWith('Bearer ') ? header.slice('Bearer '.length).trim() : '';
  const { key, reason } = await agentKeyService.verify(raw);
  if (!key) {
    res.status(401).json({
      jsonrpc: '2.0',
      error: {
        code: -32001,
        message:
          reason === 'expired'
            ? 'Agent key expired — ask platform staff for a fresh one.'
            : 'Invalid or missing agent key (Authorization: Bearer fba_…).',
      },
      id: null,
    });
    return;
  }
  if (agentRateLimitExceeded(key.id)) {
    res.status(429).json({
      jsonrpc: '2.0',
      error: { code: -32029, message: 'Agent rate limit exceeded — slow down and retry.' },
      id: null,
    });
    return;
  }

  const server = buildServer(key);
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
    console.error('[mcp] request failed:', err);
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
