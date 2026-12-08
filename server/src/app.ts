import express from 'express';
import cors from 'cors';
import compression from 'compression';
import path from 'path';
import apiRouter from './routes/index.js';
import mcpRouter from './mcp/mcp.router.js';
import vendorMcpRouter from './mcp/vendor-mcp.router.js';
import { errorHandler } from './middleware/errorHandler.js';
import { isProduction } from './config/env.js';

const isVercel = process.env.VERCEL === '1';

const app = express();

// Middleware
app.use(compression());
app.use(cors({
  origin: isProduction
    ? (origin, callback) => {
        // Allow requests with no origin (mobile apps, curl, server-to-server)
        // and any origin for public API endpoints
        callback(null, true);
      }
    : [
        'http://localhost:5173',
        'http://127.0.0.1:5173',
        'http://localhost:5174',
        'http://127.0.0.1:5174',
        'http://localhost:8080',
      ],
  credentials: true,
}));
// Paystack signs the webhook body, so the HMAC must be computed over the EXACT
// bytes Paystack sent — the handler needs a Buffer, not a parsed object.
// body-parser skips every parser once `req._body` is set, so the raw parser has to
// run BEFORE express.json() below. The `raw()` inside the webhook router itself is
// too late: it silently no-ops, req.body arrives as a parsed object, and
// `req.body.toString()` yields the string "[object Object]" — which is how every
// Paystack event (orders, pre-order batches, payout transfers, wallet top-ups) 400'd
// for the entire life of this project. Do not move this below express.json().
app.use('/api/webhooks/paystack', express.raw({ type: 'application/json' }));

app.use(express.json({ limit: '10mb' }));
app.use(express.urlencoded({ extended: true }));

// API responses carry live data (POS catalog/search, sessions, KDS, orders).
// Never let a browser or proxy cache them: Express adds an ETag by default and
// sets no Cache-Control, so the POS web app could serve a STALE cached result
// (e.g. an empty product search from before the catalog/search changed) instead
// of revalidating. `no-store` forces every API read to hit the server fresh.
app.use('/api', (_req, res, next) => {
  res.set('Cache-Control', 'no-store');
  next();
});

// MCP endpoint for BYA onboarding agents (fba_ keys). Mounted at /api/mcp so
// the existing hosting rewrite (/api/** → Cloud Run) reaches it — and mounted
// BEFORE the /api router so it wins the match.
app.use('/api/mcp', mcpRouter);

// MCP endpoint for the Asetena WhatsApp marketplace — a DIFFERENT server with a
// different audience: read/order tools spanning every store staff have made
// discoverable, authenticated by one partner bearer token (ASETENA_MCP_TOKEN),
// where /api/mcp above is one agent key scoped to one store. Same reason for
// the mount point and the ordering.
app.use('/api/vendor-mcp', vendorMcpRouter);

// API routes
app.use('/api', apiRouter);

// Serve React app in production (skip on Vercel — CDN serves the frontend)
if (isProduction && !isVercel) {
  const clientDistPath = path.resolve(process.cwd(), 'client/dist');

  app.use(express.static(clientDistPath));

  // Serve super-admin SPA for /super/* routes
  app.get('/super/*', (req, res) => {
    res.sendFile(path.join(clientDistPath, 'super', 'index.html'));
  });

  // SPA fallback - serve index.html for all non-API routes
  app.get('*', (req, res) => {
    // Don't serve index.html for API routes
    if (req.path.startsWith('/api')) {
      return res.status(404).json({ success: false, message: 'API route not found' });
    }
    res.sendFile(path.join(clientDistPath, 'index.html'));
  });
}

// Error handler
app.use(errorHandler);

export default app;
