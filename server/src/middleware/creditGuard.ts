import { asyncHandler } from './errorHandler.js';
import { billingContextService } from '../services/billing-context.service.js';

export function requireCredits(featureType: string) {
  return asyncHandler(async (req: any, _res: any, next: any) => {
    await billingContextService.requireCredits(req.tenantId, featureType, req.user?.id);
    next();
  });
}
