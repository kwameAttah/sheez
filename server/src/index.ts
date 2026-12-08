import app from './app.js';
import { config } from './config/env.js';

const PORT = config.port;

const server = app.listen(PORT, () => {
  console.log(`
╔═══════════════════════════════════════════════════════════╗
║                                                           ║
║   🍔  SHEEZ API SERVER                                 ║
║                                                           ║
║   Server running on http://localhost:${PORT}                 ║
║   Environment: ${config.nodeEnv.padEnd(10)}                            ║
║                                                           ║
╚═══════════════════════════════════════════════════════════╝
  `);
});

// Graceful shutdown — release DB connections so Supabase pooler slots are freed
async function shutdown(signal: string) {
  console.log(`\n[shutdown] ${signal} received — closing server…`);
  // No Postgres connections to release — all data is on Firestore.
  server.close(() => {
    console.log('[shutdown] HTTP server closed.');
    process.exit(0);
  });
  // Force exit after 5s if server.close() hangs
  setTimeout(() => process.exit(1), 5000).unref();
}

process.on('SIGTERM', () => shutdown('SIGTERM'));
process.on('SIGINT', () => shutdown('SIGINT'));
