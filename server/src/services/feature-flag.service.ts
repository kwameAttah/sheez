import { getTenantId, hasTenantContext } from '../lib/tenant-context.js';
import { featureService } from './super-admin/feature.service.js';
import { UserRole } from '../constants/enums.js';

// ==================== Types ====================

interface UserContext {
  userId?: string;
  role?: UserRole;
}

// ==================== Cache ====================

interface CacheEntry {
  data: any;
  expiresAt: number;
}

const CACHE_TTL_MS = 60_000; // 60 seconds
const cache = new Map<string, CacheEntry>();

function getCacheKey(): string {
  const tenantId = hasTenantContext() ? getTenantId() : 'default';
  return `${tenantId}:platform-features`;
}

function getCached(key: string): any | null {
  const entry = cache.get(key);
  if (!entry) return null;
  if (Date.now() > entry.expiresAt) {
    cache.delete(key);
    return null;
  }
  return entry.data;
}

function setCache(key: string, data: any): void {
  cache.set(key, { data, expiresAt: Date.now() + CACHE_TTL_MS });
}

// ==================== Service ====================

export const featureFlagService = {
  async resolveFlags(_userContext: UserContext): Promise<Record<string, boolean>> {
    if (!hasTenantContext()) return {};

    const tenantId = getTenantId();
    const cacheKey = getCacheKey();

    const cached = getCached(cacheKey);
    if (cached) return cached;

    const result = await featureService.resolveFeaturesForTenant(tenantId);
    setCache(cacheKey, result);
    return result;
  },

  async isEnabled(flagKey: string, _userContext: UserContext): Promise<boolean> {
    if (!hasTenantContext()) return false;

    const flags = await this.resolveFlags(_userContext);
    return flags[flagKey] ?? false;
  },

  /**
   * Drop this tenant's cached flag map after a toggle so the change is visible
   * immediately. Builds the key from the argument (not AsyncLocalStorage) so
   * super-admin callers without tenant context can invalidate too. In-instance
   * only — other Cloud Run instances refresh within the 60s TTL.
   */
  invalidate(tenantId: string): void {
    cache.delete(`${tenantId}:platform-features`);
  },
};
