import 'dart:js_interop';

import 'package:web/web.dart' as web;

const _rootId = 'fb-receipt-print-root';
const _styleId = 'fb-receipt-print-style';

/// Prints a receipt by injecting it into the **live** page and calling
/// `window.print()`, with a scoped `@media print` stylesheet ([css]) that hides
/// everything except the receipt container.
///
/// Why inject into the live document rather than a hidden iframe or a new tab:
/// Android's print pipeline rasterizes the **top-level document** (so an iframe
/// prints the host app screen), and its print spooler renders pages **lazily
/// from the live document** — opening a new tab and closing it tears that
/// document down mid-print ("There was a problem printing the page"). Injecting
/// into the live page, which stays alive, avoids both. Works uniformly on
/// Android, iOS, and desktop. Web-only; selected via conditional import.
void printReceiptHtml(String innerHtml, String css) {
  // Remove leftovers from a previous print (kept in the DOM, hidden on screen).
  web.document.getElementById(_rootId)?.remove();
  web.document.getElementById(_styleId)?.remove();

  final style = web.document.createElement('style') as web.HTMLStyleElement;
  style.id = _styleId;
  style.textContent = css;
  web.document.head!.appendChild(style); // style first → no on-screen flash

  final root = web.document.createElement('div') as web.HTMLElement;
  root.id = _rootId;
  root.innerHTML = innerHtml.toJS;
  web.document.body!.appendChild(root);

  web.window.print();
  // Intentionally no cleanup here: removing now can race the print spooler,
  // which reads from the live document. The injected nodes are display:none on
  // screen and are removed at the start of the next print.
}
