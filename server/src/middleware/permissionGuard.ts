import { Request, Response, NextFunction } from 'express';
import { permissionService } from '../services/permission.service.js';
import { AppError } from './errorHandler.js';

export const requirePermission = (key: string) => {
  return async (req: Request, _res: Response, next: NextFunction) => {
    try {
      if (!req.user) {
        throw new AppError(401, 'Authentication required');
      }

      const allowed = await permissionService.hasPermission(req.user.role, key);

      if (!allowed) {
        throw new AppError(403, 'Insufficient permissions');
      }

      next();
    } catch (error) {
      next(error);
    }
  };
};
