import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../../../core/theme/app_colors.dart';
import '../data/meal_checkin.dart';

/// The prepaid meal card: drawn like a bank card (the number in groups of
/// four, a chip, the holder's name) in the canteen's green, with a barcode of
/// the number so any handheld scanner reads it into the card station.
///
/// The barcode carries the card number's digits (Code 128), the same string the
/// serving list matches, so a scan works through an internet drop.

class MealCardData {
  const MealCardData({
    required this.name,
    required this.group,
    required this.number,
    required this.scanValue,
    required this.programmeName,
    required this.institutionName,
  });
  final String name;
  final String group;

  /// The number as printed, "9012 3456 7890 1234".
  final String number;

  /// What the barcode carries (the digits, no spaces).
  final String scanValue;
  final String programmeName;
  final String institutionName;
}

class MealPrepaidCard extends StatelessWidget {
  const MealPrepaidCard({super.key, required this.data});
  final MealCardData data;

  /// The proportions of a bank card (85.6 × 54 mm), at a fixed design size.
  static const Size designSize = Size(428, 270);

  @override
  Widget build(BuildContext context) {
    final d = data;
    return SizedBox.fromSize(
      size: designSize,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(18),
        child: DecoratedBox(
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [AppColors.sage500, AppColors.sage800],
            ),
          ),
          child: Stack(
            children: [
              // The canteen's orange, as a sun rising off the corner of the card.
              Positioned(
                right: -70,
                top: -90,
                child: Container(
                  width: 230,
                  height: 230,
                  decoration: BoxDecoration(shape: BoxShape.circle, color: AppColors.brand500.withValues(alpha: 0.28)),
                ),
              ),
              Positioned(
                right: -20,
                top: -40,
                child: Container(
                  width: 120,
                  height: 120,
                  decoration: BoxDecoration(shape: BoxShape.circle, color: AppColors.brand400.withValues(alpha: 0.30)),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 18, 22, 18),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            d.institutionName,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: Color(0xE6FFFFFF)),
                          ),
                        ),
                        const SizedBox(width: 10),
                        const Text(
                          'Prepaid meal card',
                          style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: AppColors.cream200),
                        ),
                      ],
                    ),
                    const SizedBox(height: 16),
                    const _Chip(),
                    const SizedBox(height: 14),
                    FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.centerLeft,
                      child: Text(
                        d.number,
                        maxLines: 1,
                        style: const TextStyle(
                          fontSize: 26,
                          fontWeight: FontWeight.w600,
                          letterSpacing: 2.4,
                          color: Colors.white,
                          fontFeatures: [FontFeature.tabularFigures()],
                          shadows: [Shadow(color: Color(0x55000000), offset: Offset(0, 1), blurRadius: 1)],
                        ),
                      ),
                    ),
                    const Spacer(),
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                d.name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700, color: Colors.white),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                '${d.group} · ${d.programmeName}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(fontSize: 12.5, color: Color(0xCCFFFFFF)),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 12),
                        // White behind the bars: a scanner needs the contrast and the quiet zone.
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 7),
                          decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(7)),
                          child: SizedBox(
                            width: 150,
                            height: 42,
                            child: CustomPaint(painter: MealBarcodePainter(d.scanValue)),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The gold contact chip, so it reads as a card at a glance.
class _Chip extends StatelessWidget {
  const _Chip();
  @override
  Widget build(BuildContext context) => Container(
        width: 46,
        height: 34,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(7),
          gradient: const LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [AppColors.cream300, AppColors.cream600],
          ),
        ),
        child: CustomPaint(painter: _ChipLines()),
      );
}

class _ChipLines extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()
      ..color = AppColors.cream800.withValues(alpha: 0.55)
      ..strokeWidth = 1;
    canvas.drawLine(Offset(0, size.height / 3), Offset(size.width, size.height / 3), p);
    canvas.drawLine(Offset(0, size.height * 2 / 3), Offset(size.width, size.height * 2 / 3), p);
    canvas.drawLine(Offset(size.width * 0.38, 0), Offset(size.width * 0.38, size.height), p);
    canvas.drawLine(Offset(size.width * 0.62, 0), Offset(size.width * 0.62, size.height), p);
  }

  @override
  bool shouldRepaint(_ChipLines old) => false;
}

/// A Code 128 barcode of [data], black on whatever is behind it.
class MealBarcodePainter extends CustomPainter {
  MealBarcodePainter(this.data);
  final String data;

  @override
  void paint(Canvas canvas, Size size) {
    if (data.isEmpty) return;
    final black = Paint()..color = Colors.black;
    for (final e in pw.Barcode.code128().make(data, width: size.width, height: size.height)) {
      if (e is pw.BarcodeBar && e.black) canvas.drawRect(Rect.fromLTWH(e.left, e.top, e.width, e.height), black);
    }
  }

  @override
  bool shouldRepaint(MealBarcodePainter old) => old.data != data;
}

MealCardData mealCardDataOf(QrCodeEntry e, {required String programmeName, required String institutionName}) => MealCardData(
      name: e.name,
      group: e.group,
      number: e.code,
      scanValue: e.key ?? e.code.replaceAll(' ', ''),
      programmeName: programmeName,
      institutionName: institutionName,
    );

/// Cards to cut out, ten to an A4 page (two across, five down), each the size
/// of a bank card, printed as the card looks on screen.
Future<Uint8List> buildMealCardsPdf({
  required String programmeName,
  required String institutionName,
  required List<QrCodeEntry> cards,
}) async {
  final doc = pw.Document(title: '$institutionName · $programmeName meal cards');
  const mm = PdfPageFormat.mm;
  const w = 85.6 * mm;
  const h = 54 * mm;
  const perPage = 10;
  final top = PdfColor.fromInt(AppColors.sage500.toARGB32());
  final bottom = PdfColor.fromInt(AppColors.sage800.toARGB32());
  // A PDF box ignores transparency, so the orange sun is mixed with the green
  // beforehand: the on-screen card's 30% orange over its green.
  final sun = PdfColor.fromInt(Color.alphaBlend(AppColors.brand500.withValues(alpha: 0.30), AppColors.sage600).toARGB32());
  final gold = PdfColor.fromInt(AppColors.cream400.toARGB32());
  final soft = PdfColor.fromInt(AppColors.cream200.toARGB32());
  for (var start = 0; start < cards.length; start += perPage) {
    final page = cards.sublist(start, min(start + perPage, cards.length));
    doc.addPage(
      pw.Page(
        pageFormat: PdfPageFormat.a4,
        margin: const pw.EdgeInsets.symmetric(horizontal: 17 * mm, vertical: 9 * mm),
        build: (_) => pw.Wrap(
          spacing: 2 * mm,
          runSpacing: 2 * mm,
          children: [
            for (final c in page)
              pw.Container(
                width: w,
                height: h,
                decoration: pw.BoxDecoration(
                  borderRadius: const pw.BorderRadius.all(pw.Radius.circular(3.2 * mm)),
                  gradient: pw.LinearGradient(begin: pw.Alignment.topLeft, end: pw.Alignment.bottomRight, colors: [top, bottom]),
                ),
                child: pw.ClipRRect(
                  horizontalRadius: 3.2 * mm,
                  verticalRadius: 3.2 * mm,
                  child: pw.Stack(
                  children: [
                    pw.Positioned(
                      right: -14 * mm,
                      top: -18 * mm,
                      child: pw.Container(
                        width: 44 * mm,
                        height: 44 * mm,
                        decoration: pw.BoxDecoration(shape: pw.BoxShape.circle, color: sun),
                      ),
                    ),
                    pw.Padding(
                      padding: const pw.EdgeInsets.fromLTRB(4.6 * mm, 3.4 * mm, 4.2 * mm, 3.4 * mm),
                      child: pw.Column(
                        crossAxisAlignment: pw.CrossAxisAlignment.start,
                        children: [
                          pw.Row(
                            children: [
                              pw.Expanded(
                                child: pw.Text(institutionName, maxLines: 1, style: pw.TextStyle(fontSize: 8.5, fontWeight: pw.FontWeight.bold, color: PdfColors.white)),
                              ),
                              pw.Text('Prepaid meal card', style: pw.TextStyle(fontSize: 7.5, fontWeight: pw.FontWeight.bold, color: soft)),
                            ],
                          ),
                          pw.SizedBox(height: 3 * mm),
                          pw.Container(
                            width: 9 * mm,
                            height: 6.6 * mm,
                            decoration: pw.BoxDecoration(color: gold, borderRadius: const pw.BorderRadius.all(pw.Radius.circular(1.3 * mm))),
                          ),
                          pw.SizedBox(height: 2.6 * mm),
                          pw.Text(c.code, maxLines: 1, style: pw.TextStyle(fontSize: 14.5, letterSpacing: 1.4, color: PdfColors.white, font: pw.Font.courierBold())),
                          pw.Spacer(),
                          pw.Row(
                            crossAxisAlignment: pw.CrossAxisAlignment.end,
                            children: [
                              pw.Expanded(
                                child: pw.Column(
                                  crossAxisAlignment: pw.CrossAxisAlignment.start,
                                  children: [
                                    pw.Text(c.name, maxLines: 1, style: pw.TextStyle(fontSize: 10.5, fontWeight: pw.FontWeight.bold, color: PdfColors.white)),
                                    pw.Text('${c.group} · $programmeName', maxLines: 1, style: pw.TextStyle(fontSize: 7, color: soft)),
                                  ],
                                ),
                              ),
                              pw.SizedBox(width: 2 * mm),
                              pw.Container(
                                padding: const pw.EdgeInsets.symmetric(horizontal: 1.6 * mm, vertical: 1.2 * mm),
                                decoration: const pw.BoxDecoration(color: PdfColors.white, borderRadius: pw.BorderRadius.all(pw.Radius.circular(1.2 * mm))),
                                child: pw.BarcodeWidget(
                                  barcode: pw.Barcode.code128(),
                                  data: c.key ?? c.code.replaceAll(' ', ''),
                                  width: 30 * mm,
                                  height: 8.5 * mm,
                                  drawText: false,
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ],
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
  return doc.save();
}
