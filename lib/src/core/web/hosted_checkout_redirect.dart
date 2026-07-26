/// Same-tab navigation to a hosted payment checkout (web only).
///
/// The customer-facing checkouts (storefront, gifts, pre-orders) must NEVER
/// open Paystack with `window.open`/`_blank`: by the time the authorization URL
/// arrives we are `await`s away from the tap's user gesture, so iOS Safari
/// blocks the popup behind an "allow pop-ups" prompt and most in-app browsers
/// (WhatsApp/Instagram, where storefront links are usually opened) silently
/// swallow it. A same-tab navigation is never popup-gated anywhere.
///
/// The return leg already exists: the server always initializes Paystack with a
/// `callback_url` of `/order/:slug?payref=REF` (or `/p/:slug/:token?payref=REF`),
/// so after paying — or cancelling on Paystack's page — the same tab lands back
/// on the public page, which verifies the reference and shows the right state.
library;

export 'hosted_checkout_redirect_io.dart'
    if (dart.library.js_interop) 'hosted_checkout_redirect_web.dart';
