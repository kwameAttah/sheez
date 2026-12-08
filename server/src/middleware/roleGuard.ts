import { Request, Response, NextFunction } from 'express';
import { UserRole } from '../constants/enums.js';
import { AppError } from './errorHandler.js';

export const requireRole = (...roles: UserRole[]) => {
  return (req: Request, _res: Response, next: NextFunction) => {
    if (!req.user) {
      throw new AppError(401, 'Authentication required');
    }

    if (!roles.includes(req.user.role)) {
      throw new AppError(403, 'Insufficient permissions');
    }

    next();
  };
};

// SYSTEM_ADMIN and OWNER sit above ADMIN, so they pass every role guard.
export const requireAdmin = requireRole(UserRole.SYSTEM_ADMIN, UserRole.OWNER, UserRole.ADMIN);
export const requireManager = requireRole(UserRole.SYSTEM_ADMIN, UserRole.OWNER, UserRole.ADMIN, UserRole.MANAGER);
export const requireCashier = requireRole(UserRole.SYSTEM_ADMIN, UserRole.OWNER, UserRole.ADMIN, UserRole.MANAGER, UserRole.CASHIER);
export const requireDriver = requireRole(UserRole.SYSTEM_ADMIN, UserRole.OWNER, UserRole.ADMIN, UserRole.MANAGER, UserRole.DRIVER);
