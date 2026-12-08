import path from 'path';

// Load .env from root directory (skip on Vercel — env vars are injected by the platform)
if (process.env.VERCEL !== '1') {
  try {
    // eslint-disable-next-line @typescript-eslint/no-var-requires
    const dotenv = require('dotenv');
    dotenv.config({ path: path.resolve(process.cwd(), '.env') });
  } catch {
    // dotenv not available — env vars must be set externally
  }
}

export const config = {
  port: parseInt(process.env.PORT || '3000', 10),
  nodeEnv: process.env.NODE_ENV || 'development',
  jwtSecret: process.env.JWT_SECRET || 'your-super-secure-secret-key',
  jwtExpiresIn: process.env.JWT_EXPIRES_IN || '7d',
  superAdminJwtSecret: process.env.SUPER_ADMIN_JWT_SECRET || 'super-admin-secret-key',
  // Public tenant-app URL used in password-reset links. Tenants are subdomain-
  // based so the real link is resolved per-tenant at send time; this is a
  // fallback when no subdomain is available.
  appUrl: process.env.APP_URL || 'http://localhost:5173',
};

export const isProduction = config.nodeEnv === 'production';
export const isDevelopment = config.nodeEnv === 'development';
