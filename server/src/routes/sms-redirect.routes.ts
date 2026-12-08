import { Router } from 'express';
import type { Request } from 'express';
import { createHash } from 'crypto';
import { FieldValue } from 'firebase-admin/firestore';
import { appDb } from '../lib/firestore.js';
import { asyncHandler } from '../middleware/errorHandler.js';

const router = Router();

// geoip-lite is loaded lazily and defensively: a redirect endpoint must never be
// able to take the whole API down. If the (optional, ~40MB) module isn't installed
// or fails to load, clicks are still logged — just without a country.
type GeoLookup = (ip: string) => { country?: string } | null;
let geoipLookup: GeoLookup | null | undefined;
async function lookupCountry(ip: string): Promise<string | null> {
  if (!ip) return null;
  if (geoipLookup === undefined) {
    try {
      const mod: any = await import('geoip-lite');
      geoipLookup = (mod.default ?? mod).lookup as GeoLookup;
    } catch (err) {
      console.error('geoip-lite unavailable — SMS clicks will have no country:', err);
      geoipLookup = null;
    }
  }
  if (!geoipLookup) return null;
  try {
    return geoipLookup(ip)?.country || null;
  } catch {
    return null;
  }
}

// Link-preview crawlers fetch the URL themselves (no human clicked) — don't count
// them, or every WhatsApp/Slack/iMessage forward would inflate the click total.
const BOT_UA_RE =
  /bot|crawler|spider|slurp|facebookexternalhit|whatsapp|telegram|slackbot|discord|twitterbot|linkedinbot|preview|embedly|pinterest|redditbot|applebot|bingbot|googlebot|headless|curl|wget|python-requests|axios|okhttp|go-http/i;

function detectDeviceType(ua: string): string {
  const lower = ua.toLowerCase();
  if (/tablet|ipad|playbook|silk/.test(lower)) return 'tablet';
  if (/mobile|iphone|android(?!.*tablet)|webos|ipod|blackberry|opera mini|iemobile/.test(lower))
    return 'mobile';
  return 'desktop';
}

function clientIp(req: Request): string {
  const xff = (req.headers['x-forwarded-for'] as string) || '';
  return xff.split(',')[0]?.trim() || req.ip || '';
}

// An address that belongs to a proxy/infrastructure, not the human visitor.
// Geolocating one gives the PROXY's country, not the visitor's — which is exactly
// how a Ghana click (Samsung/Chrome data-saver routes through Google's
// 66.249.64.0/19 proxy, e.g. 66.249.93.3) got reported as Brazil, the Google data
// centre geoip-lite places that range in. Private/reserved ranges are skipped for
// the same reason. IPv6 visitors are still geolocated (only Google/loopback/
// unique-local v6 is skipped). Extend the list as other datacenter proxies show up.
function isNonVisitorIp(ip: string): boolean {
  if (!ip) return true;
  const m = ip.match(/^(\d{1,3})\.(\d{1,3})\.\d{1,3}\.\d{1,3}$/);
  if (!m) {
    const v6 = ip.toLowerCase();
    if (v6 === '::1' || v6.startsWith('fe80:') || v6.startsWith('fc') || v6.startsWith('fd')) {
      return true; // loopback / link-local / unique-local
    }
    // Google IPv6 (crawler / data-saver proxy) blocks.
    if (v6.startsWith('2001:4860:') || v6.startsWith('2404:6800:') || v6.startsWith('2607:f8b0:')) {
      return true;
    }
    return false; // real IPv6 visitor — geolocate it
  }
  const a = Number(m[1]);
  const b = Number(m[2]);
  if (a === 0 || a === 10 || a === 127) return true; // this-host / private / loopback
  if (a === 192 && b === 168) return true; // private
  if (a === 172 && b >= 16 && b <= 31) return true; // private
  if (a === 169 && b === 254) return true; // link-local
  if (a === 100 && b >= 64 && b <= 127) return true; // CGNAT (100.64.0.0/10)
  if (a === 66 && b === 249) return true; // Google crawler / data-saver proxy (66.249.0.0/16)
  return false;
}

// The visitor's real IP for geolocation: the first PUBLIC, non-proxy address in
// the X-Forwarded-For chain (walked left-to-right, so a misordered chain still
// finds it). Returns '' when the whole chain is proxy/private — the caller then
// records NO country rather than the proxy's, so a hidden visitor reads "Unknown"
// instead of a wrong country.
function visitorIpForGeo(req: Request): string {
  const xff = (req.headers['x-forwarded-for'] as string) || '';
  for (const part of xff.split(',')) {
    const ip = part.trim();
    if (ip && !isNonVisitorIp(ip)) return ip;
  }
  return '';
}

const FALLBACK_URL = process.env.APP_URL || 'https://sheez-app.web.app';

// GET /api/r/:code — public, unauthenticated tracked redirect for SMS-campaign
// links. Resolves the campaign_links doc across ALL tenants by its unique code
// (collection-group, tenant derived from the doc path — same pattern as the
// Hubtel delivery webhook), logs a click (approx. country + device), then 302s to
// the real destination. Never throws to the visitor.
router.get(
  '/:code',
  asyncHandler(async (req, res) => {
    const { code } = req.params;

    const snap = await appDb()
      .collectionGroup('campaign_links')
      .where('code', '==', code)
      .limit(1)
      .get();

    if (snap.empty) {
      return res.redirect(302, FALLBACK_URL);
    }

    const linkDoc = snap.docs[0];
    const link = linkDoc.data() as { campaignId: string; destinationUrl: string };
    const destination = link.destinationUrl || FALLBACK_URL;

    const ua = (req.headers['user-agent'] as string) || '';
    const tenantRoot = linkDoc.ref.parent.parent; // tenants/{tenantId}
    if (tenantRoot && ua && !BOT_UA_RE.test(ua)) {
      const rawIp = clientIp(req); // best-effort IP for the visitor hash (dedup)
      // Offline IP→country, but ONLY on the visitor's real IP — never a Google/
      // data-saver proxy or private address, which resolve to the proxy's country
      // (that is the Ghana-click-shows-Brazil bug). No real IP → no country.
      const geoIp = visitorIpForGeo(req);
      const country = geoIp ? await lookupCountry(geoIp) : null;
      const visitorHash = createHash('sha256').update(`${rawIp}|${ua}`).digest('hex');
      // Await the writes: Cloud Run throttles CPU after the response returns, so a
      // fire-and-forget log would often be dropped. One round-trip (~tens of ms) is
      // imperceptible on a redirect. Failures must never block the redirect.
      try {
        await Promise.all([
          tenantRoot.collection('sms_campaign_clicks').doc().set({
            campaignId: link.campaignId,
            campaignLinkId: linkDoc.id,
            code,
            country,
            deviceType: detectDeviceType(ua),
            visitorHash,
            createdAt: FieldValue.serverTimestamp(),
          }),
          linkDoc.ref.set({ clickCount: FieldValue.increment(1) }, { merge: true }),
          tenantRoot
            .collection('sms_campaigns')
            .doc(link.campaignId)
            .set({ totalClicks: FieldValue.increment(1) }, { merge: true }),
        ]);
      } catch (err) {
        console.error('SMS click log failed:', err);
      }
    }

    res.redirect(302, destination);
  }),
);

export default router;
