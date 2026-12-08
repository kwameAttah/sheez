import { Request, Response, NextFunction } from 'express';
import { setBranchContext } from '../lib/tenant-context.js';
import { branchService } from '../services/branch.service.js';
import { AppError } from './errorHandler.js';

/**
 * Step 4 (after authenticate → resolveTenant → verifyUser): resolve the ACTIVE
 * branch for the request and stash it on the tenant context so every
 * branch-scoped read/write derives from `getBranchId()`.
 *
 * Security: the `x-branch-id` header is advisory only. Authorization is decided
 * entirely from the user's server-side membership (`req.user.branchIds` /
 * `allBranches`, loaded by verifyUser). A header outside the user's membership
 * is rejected (403) — it never silently scopes another branch's data.
 *
 * Zero-friction: when multi-branch is OFF (the default for almost all tenants),
 * the header is ignored and the default "Main" branch is forced, so behaviour is
 * identical to a single-location system.
 */
export const resolveBranch = async (
  req: Request,
  _res: Response,
  next: NextFunction,
) => {
  try {
    const user = req.user;
    if (!user) throw new AppError(401, 'Authentication required');

    const config = await branchService.getConfig();
    const memberBranches = user.branchIds ?? [];
    const allBranches = user.allBranches === true;

    // Single-branch / un-entitled tenants: ignore the header, force default.
    if (!config.multiBranchEnabled) {
      setBranchContext({
        branchId: config.defaultBranchId,
        branchCode: undefined,
        branchIds: memberBranches,
        allBranches,
      });
      return next();
    }

    const headerBranch =
      typeof req.headers['x-branch-id'] === 'string'
        ? (req.headers['x-branch-id'] as string).trim()
        : '';

    let branchId: string;
    let branchCode: string | undefined;

    if (headerBranch) {
      const permitted = allBranches || memberBranches.includes(headerBranch);
      if (!permitted) {
        throw new AppError(403, 'You do not have access to the selected branch');
      }
      const branch = await branchService.getActive(headerBranch);
      if (!branch) throw new AppError(403, 'Selected branch not found or inactive');
      branchId = branch.id;
      branchCode = branch.code;
    } else {
      // No header: fall back to the user's first branch (or the default for
      // all-branches users). A non-allBranches user with no membership is an
      // explicit misconfiguration.
      const fallback = allBranches ? config.defaultBranchId : memberBranches[0];
      if (!fallback) {
        throw new AppError(403, 'No branch assigned. Contact an administrator.');
      }
      branchId = fallback;
      const branch = await branchService.getActive(fallback);
      branchCode = branch?.code;
    }

    setBranchContext({ branchId, branchCode, branchIds: memberBranches, allBranches });
    return next();
  } catch (error) {
    next(error);
  }
};
