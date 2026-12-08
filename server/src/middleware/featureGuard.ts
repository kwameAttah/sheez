import { Request, Response, NextFunction } from 'express';
import { featureFlagService } from '../services/feature-flag.service.js';
import { AppError } from './errorHandler.js';

export const featureGuard = (flagKey: string) => {
  return async (req: Request, _res: Response, next: NextFunction) => {
    try {
      const userContext = req.user
        ? { userId: req.user.id, role: req.user.role }
        : {};

      const enabled = await featureFlagService.isEnabled(flagKey, userContext);

      if (!enabled) {
        throw new AppError(403, `Feature '${flagKey}' is not available`);
      }

      next();
    } catch (error) {
      next(error);
    }
  };
};
