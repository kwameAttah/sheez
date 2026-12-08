import { Request, Response, NextFunction } from 'express';
import { AppError } from './errorHandler.js';
import { privateLinkService, type PrivateLink } from '../services/private-link.service.js';
import { privateOrderConfigService } from '../services/private-order-config.service.js';
import { branchService } from '../services/branch.service.js';
import { featureFlagService } from '../services/feature-flag.service.js';
import { setBranchContext } from '../lib/tenant-context.js';

declare global {
  namespace Express {
    interface Request {
      privateLink?: PrivateLink;
    }
  }
}

/**
 * Resolves a private ordering link from the URL token
 * (/api/p/:tenantSlug/:linkToken/...). Runs AFTER resolvePublicTenant, inside
 * the tenant context. 404s — indistinguishable from a dead URL — when the
 * module is off, the token is unknown, or the link is disabled, so the token
 * stays the only key that opens the door.
 */
export const resolvePrivateLink = async (req: Request, _res: Response, next: NextFunction) => {
  try {
    const token = req.params.linkToken;
    if (!token) throw new AppError(404, 'Not found');

    // Platform entitlement: the tenant must have the `private_orders` feature
    // (super-admin toggled), same gate the admin UI uses to show the module.
    const entitled = await featureFlagService.isEnabled('private_orders', {});
    if (!entitled) throw new AppError(404, 'Not found');

    const config = await privateOrderConfigService.get();
    if (!config.enabled) throw new AppError(404, 'Not found');

    const link = await privateLinkService.getByToken(token);
    if (!link) throw new AppError(404, 'Not found');

    // Per-branch link on a multi-branch tenant: stamp orders to that branch
    // (same pattern as the public storefront's branch routing).
    if (link.branchId) {
      const branchingCfg = await branchService.getConfig();
      if (branchingCfg.multiBranchEnabled) {
        const branch = await branchService.getActive(link.branchId);
        if (branch) {
          setBranchContext({
            branchId: branch.id,
            branchCode: branch.code,
            branchIds: [],
            allBranches: false,
          });
        }
      }
    }

    req.privateLink = link;
    next();
  } catch (error) {
    next(error);
  }
};
