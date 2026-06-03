import 'dart:typed_data';

import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';

import '../../../models/sale.dart';
import '../../../models/store_settings.dart';

/// Builds an 80mm thermal-style receipt PDF from a completed [Sale] and the
/// store [settings] (name, header/footer, currency symbol). Used both right
/// after checkout and when reprinting from sales history.
Future<Uint8List> buildReceiptPdf(Sale sale, StoreSettings settings) async {
  final doc = pw.Document();
  final symbol = settings.currencySymbol;
  String money(double v) => '$symbol${v.toStringAsFixed(2)}';
  final dateStr = DateFormat('dd MMM yyyy · HH:mm').format(sale.createdAt);

  pw.Widget row(String label, String value, {bool bold = false}) => pw.Padding(
        padding: const pw.EdgeInsets.symmetric(vertical: 1),
        child: pw.Row(
          mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
          children: [
            pw.Text(label,
                style: pw.TextStyle(
                    fontSize: 9,
                    fontWeight: bold ? pw.FontWeight.bold : pw.FontWeight.normal)),
            pw.Text(value,
                style: pw.TextStyle(
                    fontSize: 9,
                    fontWeight: bold ? pw.FontWeight.bold : pw.FontWeight.normal)),
          ],
        ),
      );

  doc.addPage(
    pw.Page(
      pageFormat: PdfPageFormat.roll80,
      margin: const pw.EdgeInsets.all(8),
      build: (context) => pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.stretch,
        children: [
          pw.Center(
            child: pw.Text(settings.name,
                style:
                    pw.TextStyle(fontSize: 14, fontWeight: pw.FontWeight.bold)),
          ),
          if ((settings.receiptHeader ?? '').isNotEmpty)
            pw.Center(
              child: pw.Text(settings.receiptHeader!,
                  textAlign: pw.TextAlign.center,
                  style: const pw.TextStyle(fontSize: 8)),
            ),
          pw.SizedBox(height: 6),
          pw.Text(sale.receiptNumber, style: const pw.TextStyle(fontSize: 9)),
          pw.Text(dateStr, style: const pw.TextStyle(fontSize: 8)),
          if (sale.customer != null)
            pw.Text(sale.customer!.name, style: const pw.TextStyle(fontSize: 8)),
          pw.Divider(thickness: 0.5),
          for (final it in sale.items)
            pw.Padding(
              padding: const pw.EdgeInsets.symmetric(vertical: 1),
              child: pw.Row(
                crossAxisAlignment: pw.CrossAxisAlignment.start,
                children: [
                  pw.Expanded(
                    child: pw.Text(
                        '${it.quantity.toStringAsFixed(0)} x ${it.productName}',
                        style: const pw.TextStyle(fontSize: 9)),
                  ),
                  pw.Text(money(it.total),
                      style: const pw.TextStyle(fontSize: 9)),
                ],
              ),
            ),
          pw.Divider(thickness: 0.5),
          row('Subtotal', money(sale.subtotal)),
          if (sale.discount > 0) row('Discount', '-${money(sale.discount)}'),
          if (sale.tax > 0) row('Tax', money(sale.tax)),
          row('Total', money(sale.total), bold: true),
          pw.SizedBox(height: 4),
          row(sale.paymentMethod.label, money(sale.amountPaid)),
          if (sale.change > 0) row('Change', money(sale.change)),
          pw.SizedBox(height: 8),
          if ((settings.receiptFooter ?? '').isNotEmpty)
            pw.Center(
              child: pw.Text(settings.receiptFooter!,
                  textAlign: pw.TextAlign.center,
                  style: const pw.TextStyle(fontSize: 8)),
            )
          else
            pw.Center(
              child: pw.Text('Thank you!',
                  style: const pw.TextStyle(fontSize: 8)),
            ),
        ],
      ),
    ),
  );
  return doc.save();
}

/// Opens the platform print dialog for [sale]'s receipt. On web this is the
/// browser print preview; on mobile/desktop the native print sheet.
Future<void> printReceipt(Sale sale, StoreSettings settings) =>
    Printing.layoutPdf(onLayout: (_) => buildReceiptPdf(sale, settings));
