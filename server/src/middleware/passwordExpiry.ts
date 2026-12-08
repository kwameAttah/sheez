import { Request, Response, NextFunction } from 'express';
import { AppError } from './errorHandler.js';
import { settingsService } from '../services/settings.service.js';
import { isPasswordExpired } from '../lib/password-expiry.js';

/**
 * Hard-enforces the tenant's password-expiry policy. Runs after `verifyUser`
 * (which stashes the user's password-age baseline on `req.passwordMeta`) on the
 * global authenticated chain — NOT on `/auth/*`, which is mounted above that
 * chain so the recovery endpoints (change-password, me, logout, touch) stay
 * reachable while every business route is blocked.
 *
 * When expired, responds 403 with code `PASSWORD_EXPIRED` so the client routes
 * the user to the change-password screen instead of hard-logging-out (a plain
 * 401 would). Fail-open: any read/compute failure lets the request through so a
 * transient settings read can't lock a tenant out of their whole app.
 */
export const enforcePasswordExpiry = async (
  req: Request,
  _res: Response,
  next: NextFunction
) => {
  try {
    const expiryDays = await settingsService.getPasswordExpiryDays();
    if (!expiryDays) return next();
    const meta = req.passwordMeta ?? {};
    if (isPasswordExpired(meta, expiryDays, Date.now())) {
      throw new AppError(
        403,
        'Your password has expired. Please set a new password to continue.',
        true,
        'PASSWORD_EXPIRED'
      );
    }
    next();
  } catch (error) {
    if (error instanceof AppError) return next(error);
    // Never lock a tenant out on an incidental failure (e.g. settings read).
    next();
  }
};
