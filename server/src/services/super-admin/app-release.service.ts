import { FieldValue } from 'firebase-admin/firestore';
import { appDb } from '../../lib/firestore.js';
import { auditService } from './audit.service.js';

// Per-platform "latest released app version" config that drives the in-app
// "Update now" prompt. Stored as one doc per platform in Firestore:
// platform_app_releases/{platform}. The actual per-tenant rollout decision is
// NOT here — that's the `system_update_channel` feature flag (tenant_features).
// This doc only answers "what is the latest version, and is it mandatory".

export type AppPlatform = 'web' | 'android' | 'ios';

export interface AppReleaseDto {
  platform: string;
  latestVersion: string;
  releaseNotes: string;
  mandatory: boolean;
  minSupportedVersion: string;
  // Direct download URL for installable builds (e.g. the Android POS APK that
  // drives the customer-facing second display). Empty when not yet published.
  downloadUrl: string;
  updatedAt: Date | null;
  updatedBy: string | null;
}

interface SetReleaseInput {
  latestVersion?: string;
  releaseNotes?: string;
  mandatory?: boolean;
  minSupportedVersion?: string;
  downloadUrl?: string;
}

const DEFAULTS = {
  latestVersion: '0.0.0',
  releaseNotes: '',
  mandatory: false,
  minSupportedVersion: '0.0.0',
  downloadUrl: '',
};

function releasesRef() {
  return appDb().collection('platform_app_releases');
}

/**
 * Compares two semver-ish "a.b.c" strings. Returns true iff `a` > `b`.
 * Missing/non-numeric parts are treated as 0, so "1.2" == "1.2.0" and a junk
 * value sorts as the lowest possible version (callers stay safe on bad input).
 */
export function semverGt(a: string, b: string): boolean {
  const pa = String(a ?? '').split('.').map((n) => parseInt(n, 10) || 0);
  const pb = String(b ?? '').split('.').map((n) => parseInt(n, 10) || 0);
  const len = Math.max(pa.length, pb.length);
  for (let i = 0; i < len; i++) {
    const x = pa[i] ?? 0;
    const y = pb[i] ?? 0;
    if (x > y) return true;
    if (x < y) return false;
  }
  return false;
}

function toDto(platform: string, d: any): AppReleaseDto {
  return {
    platform,
    latestVersion: d?.latestVersion ?? DEFAULTS.latestVersion,
    releaseNotes: d?.releaseNotes ?? DEFAULTS.releaseNotes,
    mandatory: d?.mandatory ?? DEFAULTS.mandatory,
    minSupportedVersion: d?.minSupportedVersion ?? DEFAULTS.minSupportedVersion,
    downloadUrl: d?.downloadUrl ?? DEFAULTS.downloadUrl,
    updatedAt: d?.updatedAt?.toDate?.() ?? null,
    updatedBy: d?.updatedBy ?? null,
  };
}

export const appReleaseService = {
  async getRelease(platform: string): Promise<AppReleaseDto> {
    const snap = await releasesRef().doc(platform).get();
    if (!snap.exists) return toDto(platform, DEFAULTS);
    return toDto(platform, snap.data());
  },

  async setRelease(platform: string, input: SetReleaseInput, superAdminId: string): Promise<AppReleaseDto> {
    const ref = releasesRef().doc(platform);
    const before = await this.getRelease(platform);

    const patch: Record<string, unknown> = {
      platform,
      updatedAt: FieldValue.serverTimestamp(),
      updatedBy: superAdminId,
    };
    if (input.latestVersion !== undefined) patch.latestVersion = input.latestVersion;
    if (input.releaseNotes !== undefined) patch.releaseNotes = input.releaseNotes;
    if (input.mandatory !== undefined) patch.mandatory = input.mandatory;
    if (input.minSupportedVersion !== undefined) patch.minSupportedVersion = input.minSupportedVersion;
    if (input.downloadUrl !== undefined) patch.downloadUrl = input.downloadUrl;
    await ref.set(patch, { merge: true });

    const after = toDto(platform, (await ref.get()).data());
    await auditService.log('APP_RELEASE', 'SET_RELEASE', superAdminId, undefined, before, after);
    return after;
  },
};
