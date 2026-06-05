/// Native / non-web stub for [printReceiptHtml].
///
/// Unreachable at runtime — `printReceipt` only calls this behind `kIsWeb`, and
/// native builds print via `Printing.layoutPdf`. It exists so the conditional
/// import in `receipt_document.dart` resolves to a real symbol off the web.
void printReceiptHtml(String innerHtml, String css) =>
    throw UnsupportedError('printReceiptHtml is web-only');
