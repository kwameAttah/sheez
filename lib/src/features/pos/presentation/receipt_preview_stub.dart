import 'package:flutter/widgets.dart';

/// Native / non-web stub for [buildReceiptPreview].
///
/// Unreachable at runtime — the receipt settings preview only calls this behind
/// `kIsWeb`, and native builds preview via `PdfPreview` (the OS rasterizes the
/// PDF). It exists so the conditional import in `receipt_settings_page.dart`
/// resolves to a real symbol off the web. Mirrors `web_printer_stub.dart`.
Widget buildReceiptPreview({
  required String innerHtml,
  required String css,
  required String signature,
}) =>
    throw UnsupportedError('buildReceiptPreview is web-only');
