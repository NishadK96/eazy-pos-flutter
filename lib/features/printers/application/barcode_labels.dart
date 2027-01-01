import 'dart:math' as math;
import 'dart:typed_data';

import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../../../core/utils/money.dart';
import '../../../core/utils/pdf_fonts.dart';
import '../domain/printer_settings.dart';

PdfPageFormat barcodeFormat(String size) {
  final (width, height) = barcodePaperSizes[size]!;
  return PdfPageFormat(width * PdfPageFormat.mm, height * PdfPageFormat.mm);
}

Future<Uint8List> buildBarcodeLabels({
  required PrinterSettings settings,
  required String size,
  required String name,
  required String code,
  required int price,
  required String store,
  String type = 'C128',
  int copies = 1,
  bool sheet = false,
  DateTime? manufactured,
  DateTime? expiry,
  String batch = '',
  bool? showPrintDate,
}) async {
  RangeError.checkValueInInterval(copies, 1, 500);
  final barcode = switch (type.toUpperCase()) {
    'C128' => pw.Barcode.code128(),
    'C39' => pw.Barcode.code39(),
    'EAN13' => pw.Barcode.ean13(),
    'EAN8' => pw.Barcode.ean8(),
    'UPCA' => pw.Barcode.upcA(),
    'UPCE' => pw.Barcode.upcE(),
    _ => throw FormatException('Unsupported barcode type: $type'),
  };
  if (code.trim().isEmpty) throw const FormatException('Missing barcode');
  barcode.verify(code);
  final label = barcodeFormat(size);
  final page = sheet ? PdfPageFormat.a4 : label;
  final margin = sheet ? 5 * PdfPageFormat.mm : 0.0;
  final columns = sheet
      ? math.min(
          settings.barcodeColumns.clamp(1, 5),
          ((page.width - 2 * margin) / label.width).floor(),
        )
      : 1;
  final rows = ((page.height - 2 * margin) / label.height).floor();
  final capacity = columns * rows;
  final theme = await PdfFonts.arabicTheme();
  final doc = pw.Document();
  String date(DateTime value) => value.toIso8601String().substring(0, 10);
  final details = [
    if (manufactured != null) 'MFG: ${date(manufactured)}',
    if (expiry != null) 'EXP: ${date(expiry)}',
    if (batch.trim().isNotEmpty) 'LOT: ${batch.trim()}',
    if (showPrintDate ?? settings.showDate) 'Printed: ${date(DateTime.now())}',
  ];
  final height = label.height - 8;
  final lineCount =
      2 +
      details.length +
      (settings.showStoreName && store.isNotEmpty ? 1 : 0) +
      (settings.showPrice ? 1 : 0);
  final font = math.min(
    label.height < 80 ? 7.0 : 9.0,
    (height - 2) / (lineCount * 1.2 + 3),
  );
  final barHeight = math.min(
    math.min(height * .48, height - 2 - lineCount * font * 1.2),
    settings.barcodeHeight * 72 / settings.barcodeDpi.clamp(72, 600),
  );
  pw.Widget text(String value, {bool bold = false}) => pw.FittedBox(
    fit: pw.BoxFit.scaleDown,
    child: PdfFonts.text(
      value,
      maxLines: 1,
      style: pw.TextStyle(
        fontSize: font,
        fontWeight: bold ? pw.FontWeight.bold : pw.FontWeight.normal,
      ),
    ),
  );
  pw.Widget sticker() => pw.Container(
    width: label.width,
    height: label.height,
    padding: const pw.EdgeInsets.symmetric(horizontal: 5, vertical: 4),
    child: pw.Column(
      mainAxisAlignment: pw.MainAxisAlignment.center,
      children: [
        if (settings.showStoreName && store.isNotEmpty) text(store),
        text(name, bold: true),
        if (settings.showPrice) text(money(price), bold: true),
        pw.SizedBox(height: 2),
        pw.BarcodeWidget(
          barcode: barcode,
          data: code,
          drawText: false,
          width:
              (label.width - 10) *
              settings.barcodeWidthPercent.clamp(40, 100) /
              100,
          height: barHeight,
        ),
        text(code),
        for (final detail in details) text(detail),
      ],
    ),
  );
  for (var start = 0; start < copies; start += capacity) {
    final count = math.min(capacity, copies - start);
    doc.addPage(
      pw.Page(
        pageFormat: page,
        theme: theme,
        margin: pw.EdgeInsets.all(margin),
        build: (_) => pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.start,
          children: [
            for (var first = 0; first < count; first += columns)
              pw.Row(
                children: [
                  for (var i = 0; i < math.min(columns, count - first); i++)
                    sticker(),
                ],
              ),
          ],
        ),
      ),
    );
  }
  return doc.save();
}
