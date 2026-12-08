import { Request, Response, NextFunction } from 'express';
import jwt from 'jsonwebtoken';
import { config } from '../config/env.js';
import { appDb } from '../lib/firestore.js';
import { apiKeyService } from '../services/super-admin/api-key.service.js';
import { AppError } from './errorHandler.js';

interface SuperAdminJwtPayload {
  superAdminId: string;
  email: string;
  role: string;
}

/**
 * Authenticates super admin users using a separate JWT secret.
 * Queries the SuperAdmin table in the central database.
 */
export const authenticateSuperAdmin = async (
  req: Request,
  _res: Response,
  next: NextFunction
) => {
  try {
    const authHeader = req.headers.authorization;

    if (!authHeader || !authHeader.startsWith('Bearer ')) {
      throw new AppError(401, 'Super admin authentication required');
    }

    const token = authHeader.split(' ')[1];

    if (!token) {
      throw new AppError(401, 'Super admin authentication required');
    }

    // Platform API keys (hashed bearer, managed from the in-app System
    // Console) authenticate machine-to-machine callers on this surface,
    // alongside the legacy portal JWT which keeps working unchanged.
    if (token.startsWith('fbk_')) {
      const key = await apiKeyService.verify(token);
      if (!key) {
        throw new AppError(401, 'Invalid or revoked API key');
      }
      req.superAdmin = { id: `apikey:${key.id}`, email: '', name: key.name, role: 'API_KEY' };
      return next();
    }

    const decoded = jwt.verify(token, config.superAdminJwtSecret) as SuperAdminJwtPayload;

    const doc = await appDb().collection('platform_super_admins').doc(decoded.superAdminId).get();
    const sa = doc.exists ? (doc.data() as any) : null;

    if (!sa || !sa.isActive) {
      throw new AppError(401, 'Super admin not found or inactive');
    }

    req.superAdmin = { id: doc.id, email: sa.email, name: sa.name, role: sa.role };
    next();
  } catch (error) {
    // TEMP DEBUG: see what token shape is actually arriving from hirobase-admin
    try {
      const authHeader = req.headers.authorization;
      const token = authHeader?.startsWith('Bearer ') ? authHeader.slice(7) : '';
      const errMsg = error instanceof Error ? error.message : String(error);
      const sigPart = token.split('.')[2] ?? '';
      console.log(
        '[superAuth-debug]',
        JSON.stringify({
          path: req.path,
          ua: req.headers['user-agent']?.slice(0, 60),
          hasHeader: !!authHeader,
          headerLen: authHeader?.length ?? 0,
          tokenLen: token.length,
          tokenStart: token.slice(0, 20),
          tokenEnd: token.slice(-20),
          sigLen: sigPart.length,
          sigEnd: sigPart.slice(-8),
          err: errMsg,
        })
      );
    } catch {
      // ignore
    }
    if (error instanceof jwt.JsonWebTokenError) {
      next(new AppError(401, 'Invalid super admin token'));
    } else if (error instanceof jwt.TokenExpiredError) {
      next(new AppError(401, 'Super admin token expired'));
    } else {
      next(error);
    }
  }
};

/**
 * Requires the super admin to have a specific role.
 */
export const requireSuperAdminRole = (...roles: string[]) => {
  return (req: Request, _res: Response, next: NextFunction) => {
    if (!req.superAdmin) {
      return next(new AppError(401, 'Super admin authentication required'));
    }

    if (!roles.includes(req.superAdmin.role)) {
      return next(new AppError(403, `Requires one of: ${roles.join(', ')}`));
    }

    next();
  };
};

export const generateSuperAdminToken = (payload: SuperAdminJwtPayload): string => {
  return jwt.sign(payload, config.superAdminJwtSecret, {
    expiresIn: '8h',
  });
};
