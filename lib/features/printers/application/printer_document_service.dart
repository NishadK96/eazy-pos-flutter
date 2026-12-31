import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show PlatformException, rootBundle;
import '../../../core/theme/font_preferences.dart';
import 'package:flutter/widgets.dart' show Matrix4;
import 'package:image/image.dart' as img;
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import '../../../core/utils/desktop_pdf_preview.dart';
import '../../../shared/models/entities.dart';
import '../domain/printer_settings.dart';
import '../../offline_pos/domain/provisional_receipt_qr.dart';
import '../../../core/utils/pdf_fonts.dart';
import 'android_bluetooth_printer.dart';
import 'windows_raw_thermal_printer.dart';
import '../../invoice_layouts/domain/invoice_layout_entities.dart';
import '../../kitchen/domain/kitchen_entities.dart';

class _PrintableDocument {
  const _PrintableDocument({required this.bytes, required this.format});

  final Uint8List bytes;
  final PdfPageFormat format;
}

class PrinterDocumentService {
  // Thermal paper needs a deliberately stronger cutoff than a screen preview.
  // Keeping the cutoff in one place also prevents small Arabic strokes and
  // anti-aliased Latin glyph edges from disappearing on low-cost 203-DPI heads.
  static const double _thermalBlackCutoff = 0.76;

  static Future<bool> previewPdfBytes(
    Uint8List bytes, {
    required String name,
    PdfPageFormat format = PdfPageFormat.a4,
  }) {
    if (_usesExternalWindowsPreview) {
      return openDesktopPdfPreview(bytes, fileName: name);
    }
    return Printing.layoutPdf(
      name: name,
      format: format,
      onLayout: (_) async => bytes,
    );
  }

  static Future<bool> printPdfBytes(
    Uint8List bytes, {
    required String name,
    Printer? printer,
    Iterable<Printer>? printers,
    PdfPageFormat format = PdfPageFormat.a4,
    bool fitThermalPrintableWidth = false,
    bool useWindowsDriver = false,
    void Function(String)? onTiming,
  }) async {
    final requested = <String, Printer>{
      for (final destination in printers ?? const <Printer>[])
        if (destination.url != 'system-print-dialog')
          destination.url: destination,
      if (printer != null && printer.url != 'system-print-dialog')
        printer.url: printer,
    }.values.toList(growable: false);
    final destinations = AndroidBluetoothPrinter.uniqueDestinations(requested);
    onTiming?.call('destinations=${destinations.length} aliases_skipped=${requested.length - destinations.length}');
    if (destinations.isNotEmpty) {
      final driverPdf = useWindowsDriver && WindowsRawThermalPrinter.supported;
      final useWindowsRawThermal =
          !driverPdf &&
          fitThermalPrintableWidth &&
          _isThermal(format) &&
          WindowsRawThermalPrinter.supported;
      // The Windows RAW path rasterizes the authoritative PDF directly at the
      // printer's native 203 DPI. Building the legacy fitted PDF first would
      // rasterize the same receipt twice and delay printing after checkout.
      final thermalDocument =
          !driverPdf &&
              fitThermalPrintableWidth &&
              _isThermal(format) &&
              !useWindowsRawThermal &&
              !destinations.every((printer) =>
                  printer.url == AndroidBluetoothPrinter.sunmiUrl)
          ? await _fitThermalPrintableWidth(bytes, format)
          : null;
      final printableBytes = thermalDocument?.bytes ?? bytes;
      final printableFormat = thermalDocument?.format ?? format;
      Future<Uint8List>? windowsRaster;
      final results = await Future.wait(
        destinations.map((destination) async {
          try {
            if (driverPdf && !AndroidBluetoothPrinter.handles(destination)) {
              onTiming?.call('Windows driver original PDF printer=${destination.name}');
            }
            final printed = AndroidBluetoothPrinter.handles(destination)
                ? await AndroidBluetoothPrinter.printPdf(
                    destination,
                    printableBytes,
                    format: printableFormat,
                    onTiming: onTiming,
                  )
                : useWindowsRawThermal
                ? await WindowsRawThermalPrinter.submit(
                    destination,
                    name,
                    await (windowsRaster ??= WindowsRawThermalPrinter.rasterize(
                      bytes,
                      format: format,
                      onTiming: onTiming,
                    )),
                  )
                : await Printing.directPrintPdf(
                    printer: destination,
                    name: name,
                    format: printableFormat,
                    usePrinterSettings: _usesExternalWindowsPreview,
                    onLayout: (_) async => printableBytes,
                  );
            return (printer: destination, error: printed ? null : 'rejected');
          } catch (error) {
            return (printer: destination, error: error);
          }
        }),
      );
      final failures = results.where((result) => result.error != null).toList();
      if (failures.isEmpty) return true;
      if (results.length == 1 &&
          failures.single.printer.url.startsWith(AndroidBluetoothPrinter.usbUrlPrefix) &&
          failures.single.error is PlatformException) {
        throw failures.single.error!;
      }
      final successes = results
          .where((result) => result.error == null)
          .toList();
      final failedNames = failures
          .map((result) => '${result.printer.name} (${result.error})')
          .join(', ');
      if (successes.isNotEmpty) {
        final successfulNames = successes
            .map((result) => result.printer.name)
            .join(', ');
        throw StateError(
          'Printed to $successfulNames, but failed to print to $failedNames. Check the failed printer and try again.',
        );
      }
      throw StateError(
        'Unable to print to $failedNames. Check the printer connections and try again.',
      );
    }
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.windows) {
      throw StateError(
        'No physical default printer is selected. Open Printer settings, scan for printers, and set one as default.',
      );
    }
    return Printing.layoutPdf(
      name: name,
      format: format,
      onLayout: (_) async => bytes,
    );
  }

  static PdfPageFormat formatFor(String paper) {
    if (paper == '58mm') {
      return PdfPageFormat(58 * PdfPageFormat.mm, 220 * PdfPageFormat.mm);
    }
    if (paper == '80mm') {
      return PdfPageFormat(80 * PdfPageFormat.mm, 260 * PdfPageFormat.mm);
    }
    if (paper == '50 × 25 mm') {
      return PdfPageFormat(50 * PdfPageFormat.mm, 25 * PdfPageFormat.mm);
    }
    return PdfPageFormat.a4;
  }

  static PdfPageFormat formatForPaperMetadata(
    String paperFormat,
    int paperWidthMm,
  ) {
    if (paperFormat == 'a4') return PdfPageFormat.a4;
    final width = paperWidthMm > 0
        ? paperWidthMm
        : paperFormat == 'thermal_58mm'
        ? 58
        : 80;
    return PdfPageFormat(
      width * PdfPageFormat.mm,
      (width == 58 ? 220 : 260) * PdfPageFormat.mm,
    );
  }

  static bool _isThermal(PdfPageFormat format) =>
      format.width <= 80.5 * PdfPageFormat.mm;

  /// Windows' PDF print path renders a page at its native size and does not
  /// shrink it to the printer driver's printable area. An 80 mm printer often
  /// exposes only about 72 mm after its hardware margins, which clips the
  /// trailing edge of full-width ERP invoices. Rasterizing the authoritative
  /// backend PDF and centering it inside a conservative printable width keeps
  /// the invoice, Arabic shaping and QR code intact.
  static Future<_PrintableDocument?> _fitThermalPrintableWidth(
    Uint8List bytes,
    PdfPageFormat format,
  ) async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.windows) return null;

    final paperWidthMm = format.width / PdfPageFormat.mm;
    // This printer's Windows driver exposes an asymmetric printable area. A
    // wider centred image is clipped on the right, so retain conservative
    // hardware-safe margins for the authoritative ERP invoice.
    final leftMarginMm = paperWidthMm >= 79 ? 2.5 : 2.0;
    final rightMarginMm = paperWidthMm >= 79 ? 9.5 : 7.0;
    final verticalMarginMm = paperWidthMm >= 79 ? 2.5 : 2.0;
    final contentWidth =
        format.width - ((leftMarginMm + rightMarginMm) * PdfPageFormat.mm);
    final leftMargin = leftMarginMm * PdfPageFormat.mm;
    final rightMargin = rightMarginMm * PdfPageFormat.mm;
    final verticalMargin = verticalMarginMm * PdfPageFormat.mm;
    final document = pw.Document();
    var pageCount = 0;
    var printableHeight = format.height;

    // Render directly at the common 203-DPI thermal head resolution. Sending
    // a 300-DPI bitmap makes the Windows driver resample thin invoice text a
    // second time, which softens glyphs even after monochrome conversion.
    await for (final page in Printing.raster(bytes, dpi: 203)) {
      final png = thermalMonochrome(await page.toPng());
      final contentHeight = contentWidth * page.height / page.width;
      final pageHeight = contentHeight + (verticalMargin * 2);
      if (pageCount == 0) printableHeight = pageHeight;
      document.addPage(
        pw.Page(
          pageFormat: PdfPageFormat(format.width, pageHeight),
          margin: pw.EdgeInsets.fromLTRB(
            leftMargin,
            verticalMargin,
            rightMargin,
            verticalMargin,
          ),
          build: (_) => pw.Image(
            pw.MemoryImage(png),
            width: contentWidth,
            height: contentHeight,
            fit: pw.BoxFit.fill,
          ),
        ),
      );
      pageCount++;
    }

    if (pageCount == 0) return null;
    return _PrintableDocument(
      bytes: await document.save(),
      // Keep the driver page height aligned with the rasterized receipt. If a
      // long thermal page is advertised as the old fixed-height format,
      // Windows scales the whole invoice down to fit and small text becomes
      // faint. Thermal rolls support a job-specific continuous page height.
      format: PdfPageFormat(format.width, printableHeight),
    );
  }

  /// Thermal heads produce much clearer small type from a monochrome raster
  /// than from anti-aliased grey pixels. Keep light backgrounds white and turn
  /// invoice text, rules and QR modules into solid black printer dots.
  @visibleForTesting
  static Uint8List thermalMonochrome(Uint8List png) {
    final decoded = img.decodePng(png);
    if (decoded == null) return png;
    for (final pixel in decoded) {
      // PDF raster pages commonly encode the page background as transparent
      // black. Treat transparent and near-transparent pixels as paper-white;
      // otherwise the thermal printer produces a solid black receipt.
      final isPaper = pixel.aNormalized < 0.5;
      // Retain enough anti-aliased edge pixels for thin ERP invoice glyphs
      // without making counters and close columns bleed together.
      final value = isPaper || pixel.luminanceNormalized >= _thermalBlackCutoff
          ? 255
          : 0;
      pixel.setRgba(value, value, value, 255);
    }
    return Uint8List.fromList(img.encodePng(decoded, level: 9));
  }

  static Future<Uint8List> sample(
    PrinterSettings settings,
    PdfPageFormat requested,
  ) async {
    final profile = settings.profileKey;
    final template = settings.templateFor(profile);
    final erpTemplate = template == PrinterTemplate.erp;
    final paper = settings.paperSizes[profile] ?? '80mm';
    final format = formatFor(paper);
    final doc = pw.Document();
    final theme = await PdfFonts.arabicTheme();
    if (settings.section == PrinterSection.barcode) {
      doc.addPage(
        pw.Page(
          pageFormat: format,
          theme: theme,
          margin: const pw.EdgeInsets.all(8),
          build: (_) => pw.Column(
            mainAxisAlignment: pw.MainAxisAlignment.center,
            children: [
              if (settings.showStoreName)
                pw.Text(
                  'EAZY POS',
                  style: pw.TextStyle(fontWeight: pw.FontWeight.bold),
                ),
              pw.Text('Sample Product', maxLines: 1),
              if (settings.showPrice)
                pw.Text(
                  'SAR 49.00',
                  style: pw.TextStyle(
                    fontSize: 13,
                    fontWeight: pw.FontWeight.bold,
                  ),
                ),
              pw.BarcodeWidget(
                barcode: pw.Barcode.code128(),
                data: 'SKU-1000',
                height: settings.barcodeHeight.toDouble(),
                drawText: true,
              ),
            ],
          ),
        ),
      );
      return doc.save();
    }
    if (settings.section == PrinterSection.billing && !erpTemplate) {
      doc.addPage(
        pw.Page(
          pageFormat: format,
          theme: theme,
          margin: pw.EdgeInsets.all(
            format.width < PdfPageFormat.a4.width ? 10 : 32,
          ),
          build: (_) => template == PrinterTemplate.detailedTaxInvoice
              ? _detailedTaxSample(settings.billingAudience)
              : _bilingualReceiptSample(settings.billingAudience),
        ),
      );
      return doc.save();
    }
    final title = switch (settings.section) {
      PrinterSection.billing =>
        settings.billingAudience == BillingAudience.business
            ? 'TAX INVOICE - B2B'
            : 'SIMPLIFIED TAX INVOICE - B2C',
      PrinterSection.quotation => 'QUOTATION',
      PrinterSection.kitchen => 'KITCHEN ORDER TICKET',
      PrinterSection.barcode => '',
    };
    doc.addPage(
      pw.Page(
        pageFormat: format,
        theme: theme,
        margin: pw.EdgeInsets.all(
          format.width < PdfPageFormat.a4.width ? 12 : 36,
        ),
        build: (_) => pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.stretch,
          children: [
            if (erpTemplate)
              pw.Align(
                alignment: pw.Alignment.centerRight,
                child: pw.Container(
                  padding: const pw.EdgeInsets.symmetric(
                    horizontal: 7,
                    vertical: 3,
                  ),
                  decoration: pw.BoxDecoration(
                    border: pw.Border.all(width: .6),
                    borderRadius: pw.BorderRadius.circular(3),
                  ),
                  child: pw.Text(
                    'ERP',
                    style: pw.TextStyle(fontWeight: pw.FontWeight.bold),
                  ),
                ),
              ),
            if (template == PrinterTemplate.bilingualReceipt) ...[
              pw.Text(
                'ARABIC & ENGLISH 3',
                textAlign: pw.TextAlign.center,
                style: pw.TextStyle(
                  fontSize: 9,
                  fontWeight: pw.FontWeight.bold,
                ),
              ),
              PdfFonts.text(
                'نموذج الفاتورة العربية والإنجليزية',
                textAlign: pw.TextAlign.center,
                style: const pw.TextStyle(fontSize: 9),
              ),
              pw.SizedBox(height: 5),
            ],
            if (template == PrinterTemplate.detailedTaxInvoice) ...[
              pw.Container(
                padding: const pw.EdgeInsets.all(8),
                decoration: pw.BoxDecoration(border: pw.Border.all(width: .7)),
                child: pw.Column(
                  crossAxisAlignment: pw.CrossAxisAlignment.start,
                  children: [
                    pw.Text(
                      'DETAILED TAX INVOICE',
                      style: pw.TextStyle(
                        fontSize: 15,
                        fontWeight: pw.FontWeight.bold,
                      ),
                    ),
                    pw.Text('Supplier: EAZY POS'),
                    pw.Text('VAT number: 300000000000003'),
                  ],
                ),
              ),
              pw.SizedBox(height: 8),
            ],
            pw.Text(
              'EAZY POS',
              textAlign: pw.TextAlign.center,
              style: pw.TextStyle(fontSize: 18, fontWeight: pw.FontWeight.bold),
            ),
            pw.SizedBox(height: 4),
            pw.Text(
              title,
              textAlign: pw.TextAlign.center,
              style: pw.TextStyle(fontWeight: pw.FontWeight.bold),
            ),
            if (settings.section == PrinterSection.billing)
              PdfFonts.text(
                settings.billingAudience == BillingAudience.business
                    ? 'فاتورة ضريبية'
                    : 'فاتورة ضريبية مبسطة',
                textAlign: pw.TextAlign.center,
                style: pw.TextStyle(fontWeight: pw.FontWeight.bold),
              ),
            pw.Divider(),
            pw.Text('Document: TEST-0001'),
            pw.Text(
              'Date: ${DateTime.now().toIso8601String().substring(0, 16).replaceFirst('T', ' ')}',
            ),
            pw.Divider(),
            _line('Sample Product', '2 x 49.00'),
            _line('Service item', '1 x 25.00'),
            pw.Divider(),
            _line('Subtotal', '123.00'),
            if (settings.section != PrinterSection.kitchen) ...[
              _line('VAT', '6.15'),
              pw.SizedBox(height: 4),
              _line('TOTAL', '129.15', bold: true),
            ],
            pw.Spacer(),
            pw.Text(
              'Printer configuration test',
              textAlign: pw.TextAlign.center,
              style: const pw.TextStyle(fontSize: 9),
            ),
          ],
        ),
      ),
    );
    return doc.save();
  }

  static pw.Widget _bilingualReceiptSample(BillingAudience audience) =>
      pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.stretch,
        children: [
          pw.Text(
            'EAZY POS',
            textAlign: pw.TextAlign.center,
            style: pw.TextStyle(fontSize: 17, fontWeight: pw.FontWeight.bold),
          ),
          PdfFonts.text(
            'جرين مارت',
            textAlign: pw.TextAlign.center,
            style: pw.TextStyle(fontSize: 15, fontWeight: pw.FontWeight.bold),
          ),
          pw.Text(
            'ARABIC & ENGLISH 3 · THERMAL RECEIPT',
            textAlign: pw.TextAlign.center,
            style: const pw.TextStyle(fontSize: 7),
          ),
          pw.SizedBox(height: 7),
          pw.Divider(borderStyle: pw.BorderStyle.dashed),
          PdfFonts.bilingual(
            audience == BillingAudience.business
                ? 'TAX INVOICE | فاتورة ضريبية'
                : 'SIMPLIFIED TAX INVOICE | فاتورة ضريبية مبسطة',
            textAlign: pw.TextAlign.center,
            style: pw.TextStyle(fontSize: 11, fontWeight: pw.FontWeight.bold),
          ),
          pw.Divider(borderStyle: pw.BorderStyle.dashed),
          _documentFact('Invoice | الفاتورة', 'TEST-0001'),
          _documentFact('Customer | العميل', 'Walk-in Customer'),
          _documentFact('Payment | الدفع', 'CASH | نقدي'),
          pw.Divider(borderStyle: pw.BorderStyle.dashed),
          _line('Sample Product × 2', '98.00'),
          _line('Service item × 1', '25.00'),
          pw.Divider(borderStyle: pw.BorderStyle.dashed),
          _line('Subtotal | المجموع', '123.00'),
          _line('VAT | الضريبة', '6.15'),
          _line('TOTAL | الإجمالي', '129.15', bold: true),
          pw.SizedBox(height: 10),
          pw.Center(
            child: pw.BarcodeWidget(
              barcode: pw.Barcode.qrCode(),
              data: 'EAZY POS|TEST-0001|129.15|6.15',
              width: 66,
              height: 66,
            ),
          ),
          pw.SizedBox(height: 6),
          PdfFonts.bilingual(
            'Thank you | شكراً لزيارتكم',
            textAlign: pw.TextAlign.center,
            crossAxisAlignment: pw.CrossAxisAlignment.center,
            style: const pw.TextStyle(fontSize: 8),
          ),
        ],
      );

  static pw.Widget _detailedTaxSample(BillingAudience audience) => pw.Column(
    crossAxisAlignment: pw.CrossAxisAlignment.stretch,
    children: [
      pw.Container(
        padding: const pw.EdgeInsets.all(12),
        decoration: pw.BoxDecoration(border: pw.Border.all(width: 1)),
        child: pw.Row(
          crossAxisAlignment: pw.CrossAxisAlignment.start,
          children: [
            pw.Expanded(
              child: pw.Column(
                crossAxisAlignment: pw.CrossAxisAlignment.start,
                children: [
                  pw.Text(
                    'DETAILED TAX INVOICE',
                    style: pw.TextStyle(
                      fontSize: 18,
                      fontWeight: pw.FontWeight.bold,
                    ),
                  ),
                  PdfFonts.text('فاتورة ضريبية تفصيلية'),
                  pw.SizedBox(height: 5),
                  pw.Text('EAZY POS'),
                  pw.Text('VAT: 300000000000003'),
                ],
              ),
            ),
            pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.end,
              children: [
                pw.Text('Invoice: TEST-0001'),
                pw.Text('Customer: Walk-in Customer'),
                pw.Text(audience == BillingAudience.business ? 'B2B' : 'B2C'),
              ],
            ),
          ],
        ),
      ),
      pw.SizedBox(height: 14),
      pw.TableHelper.fromTextArray(
        headers: const ['#', 'Product', 'Qty', 'Unit price', 'VAT', 'Total'],
        data: const [
          ['1', 'Sample Product', '2', '49.00', '4.90', '102.90'],
          ['2', 'Service item', '1', '25.00', '1.25', '26.25'],
        ],
        headerStyle: pw.TextStyle(fontWeight: pw.FontWeight.bold),
        headerDecoration: const pw.BoxDecoration(color: PdfColors.grey300),
        border: pw.TableBorder.all(width: .5),
        cellPadding: const pw.EdgeInsets.all(5),
      ),
      pw.SizedBox(height: 14),
      pw.Align(
        alignment: pw.Alignment.centerRight,
        child: pw.SizedBox(
          width: 240,
          child: pw.Container(
            padding: const pw.EdgeInsets.all(10),
            decoration: pw.BoxDecoration(border: pw.Border.all(width: .7)),
            child: pw.Column(
              children: [
                _line('Subtotal', '123.00'),
                _line('VAT', '6.15'),
                pw.Divider(),
                _line('Grand total', '129.15', bold: true),
              ],
            ),
          ),
        ),
      ),
      pw.Spacer(),
      pw.Row(
        children: [
          pw.Expanded(child: pw.Text('Receiver signature: ____________')),
          pw.Expanded(child: pw.Text('Salesperson signature: __________')),
        ],
      ),
    ],
  );

  static Future<Uint8List> receipt(
    Sale sale,
    String businessName,
    PrinterSettings settings,
    PdfPageFormat requested, {
    bool arabic = false,
  }) async {
    final profile = sale.customer.isBusiness
        ? 'billing-business'
        : 'billing-retail';
    final template = settings.templateFor(profile);
    final erpTemplate = template == PrinterTemplate.erp;
    final format = formatFor(settings.paperSizes[profile] ?? '80mm');
    final doc = pw.Document();
    final theme = await PdfFonts.arabicTheme();
    doc.addPage(
      pw.Page(
        pageFormat: format,
        theme: theme,
        margin: pw.EdgeInsets.all(
          format.width < PdfPageFormat.a4.width ? 12 : 36,
        ),
        build: (_) => pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.stretch,
          children: [
            if (template == PrinterTemplate.detailedTaxInvoice)
              pw.Container(
                padding: const pw.EdgeInsets.all(10),
                decoration: pw.BoxDecoration(border: pw.Border.all(width: .8)),
                child: pw.Column(
                  crossAxisAlignment: pw.CrossAxisAlignment.start,
                  children: [
                    pw.Text(
                      sale.serverId == null ? 'PROVISIONAL DETAILED RECEIPT' : 'DETAILED TAX INVOICE',
                      style: pw.TextStyle(
                        fontSize: 18,
                        fontWeight: pw.FontWeight.bold,
                      ),
                    ),
                    PdfFonts.text(sale.serverId == null ? 'إيصال مؤقت تفصيلي' : 'فاتورة ضريبية تفصيلية'),
                    pw.SizedBox(height: 6),
                    PdfFonts.text(
                      businessName.toUpperCase(),
                      style: pw.TextStyle(fontWeight: pw.FontWeight.bold),
                    ),
                    pw.Text('Invoice: ${sale.invoiceNo}'),
                    PdfFonts.text('Customer: ${sale.customer.name}'),
                    if (sale.customer.taxNumber?.isNotEmpty == true)
                      pw.Text('Customer VAT: ${sale.customer.taxNumber}'),
                  ],
                ),
              )
            else if (erpTemplate)
              pw.Container(
                padding: const pw.EdgeInsets.all(8),
                decoration: pw.BoxDecoration(
                  border: pw.Border.all(width: .7),
                  borderRadius: pw.BorderRadius.circular(4),
                ),
                child: pw.Row(
                  children: [
                    pw.Expanded(
                      child: PdfFonts.text(
                        businessName.toUpperCase(),
                        style: pw.TextStyle(
                          fontSize: 17,
                          fontWeight: pw.FontWeight.bold,
                        ),
                      ),
                    ),
                    pw.Text(
                      'ERP',
                      style: pw.TextStyle(fontWeight: pw.FontWeight.bold),
                    ),
                  ],
                ),
              )
            else
              PdfFonts.text(
                businessName.toUpperCase(),
                textAlign: pw.TextAlign.center,
                style: pw.TextStyle(
                  fontSize: 18,
                  fontWeight: pw.FontWeight.bold,
                ),
              ),
            if (erpTemplate || template == PrinterTemplate.detailedTaxInvoice)
              pw.SizedBox(height: 8),
            if (template == PrinterTemplate.bilingualReceipt) ...[
              pw.Text(
                'ARABIC & ENGLISH 3',
                textAlign: pw.TextAlign.center,
                style: pw.TextStyle(
                  fontSize: 8,
                  fontWeight: pw.FontWeight.bold,
                ),
              ),
              PdfFonts.text(
                'فاتورة ثنائية اللغة',
                textAlign: pw.TextAlign.center,
              ),
            ],
            PdfFonts.text(
              sale.status == 'open_order'
                  ? arabic
                        ? 'فاتورة أولية - طلب مفتوح'
                        : 'INTERIM BILL — OPEN ORDER'
                  : sale.syncStatus == SyncStatus.pending
                  ? arabic
                        ? 'إيصال مؤقت غير متصل'
                        : 'PROVISIONAL OFFLINE RECEIPT'
                  : sale.customer.isBusiness
                  ? arabic
                        ? 'فاتورة ضريبية'
                        : 'TAX INVOICE'
                  : arabic
                  ? 'فاتورة ضريبية مبسطة'
                  : 'SIMPLIFIED TAX INVOICE',
              textAlign: pw.TextAlign.center,
            ),
            if (!arabic && sale.syncStatus != SyncStatus.pending)
              PdfFonts.text(
                sale.customer.isBusiness
                    ? 'فاتورة ضريبية'
                    : 'فاتورة ضريبية مبسطة',
                textAlign: pw.TextAlign.center,
              ),
            pw.Divider(),
            _documentFact(arabic ? 'الفاتورة' : 'Invoice', sale.invoiceNo),
            _documentFact(arabic ? 'العميل' : 'Customer', sale.customer.name),
            if (sale.customer.taxNumber?.isNotEmpty == true)
              _documentFact(
                arabic ? 'الرقم الضريبي' : 'VAT',
                sale.customer.taxNumber!,
              ),
            _documentFact(
              arabic ? 'الدفع' : 'Payment',
              _paymentLabel(sale.paymentMethod, arabic),
            ),
            pw.Divider(),
            if (template == PrinterTemplate.detailedTaxInvoice) ...[
              _detailedTableHeader(arabic),
              pw.Divider(height: 8),
              for (final item in sale.items) _detailedReceiptItem(item, arabic),
            ] else
              for (final item in sale.items) _receiptItem(item, arabic),
            pw.Divider(),
            _line(arabic ? 'الضريبة' : 'Tax', _money(sale.tax)),
            _line(arabic ? 'الخصم' : 'Discount', _money(sale.discount)),
            _line(
              arabic ? 'الإجمالي' : 'TOTAL',
              _money(sale.total),
              bold: true,
            ),
            if (sale.payments.length > 1) ...[
              pw.Divider(),
              for (final payment in sale.payments)
                _line(
                  _paymentLabel(payment.method, arabic),
                  _money(payment.amount),
                ),
            ],
            if (sale.syncStatus == SyncStatus.pending &&
                sale.status != 'open_order') ...[
              pw.SizedBox(height: 12),
              pw.Center(
                child: pw.BarcodeWidget(
                  barcode: pw.Barcode.qrCode(),
                  data: provisionalReceiptQrData(sale, businessName),
                  width: 92,
                  height: 92,
                ),
              ),
              pw.SizedBox(height: 8),
              pw.Text(
                'PROVISIONAL — NOT A FINAL ZATCA INVOICE',
                textAlign: pw.TextAlign.center,
                style: pw.TextStyle(
                  fontSize: 8,
                  fontWeight: pw.FontWeight.bold,
                ),
              ),
              pw.Text(
                'The official invoice number and ZATCA status are issued after synchronization.',
                textAlign: pw.TextAlign.center,
                style: const pw.TextStyle(fontSize: 7),
              ),
            ],
            if (sale.status == 'open_order') ...[
              pw.SizedBox(height: 10),
              pw.Text(
                arabic
                    ? 'طلب مفتوح — ليست فاتورة ضريبية'
                    : 'OPEN ORDER — NOT A TAX INVOICE',
                textAlign: pw.TextAlign.center,
                style: pw.TextStyle(
                  fontSize: 8,
                  fontWeight: pw.FontWeight.bold,
                ),
              ),
            ],
            pw.SizedBox(height: 14),
            if (!arabic) pw.Text('Thank you', textAlign: pw.TextAlign.center),
            if (arabic)
              PdfFonts.text('شكراً لكم', textAlign: pw.TextAlign.center),
          ],
        ),
      ),
    );
    return doc.save();
  }

  static Future<Uint8List> offlineLayoutReceipt(
    Sale sale,
    OfflineInvoiceLayoutBundle bundle, {
    bool arabic = false,
    String? fallbackBusinessName,
    String? fallbackVatNumber,
    String? phaseOneQr,
  }) async {
    final manifest = bundle.manifest;
    final locale = _map(manifest['locale']);
    final bilingual = locale['bilingual'] == true;
    arabic =
        arabic ||
        bilingual ||
        '${locale['primary_locale'] ?? locale['language']}'.startsWith('ar') ||
        locale['direction'] == 'rtl';
    final page = _map(manifest['page']);
    final labels = _map(manifest['labels']);
    final business = _map(manifest['business']);
    final location = _map(manifest['location']);
    final visible = _map(manifest['visible_fields']);
    final invoiceIdentity = _map(manifest['invoice_identity']);
    final identityEnabled = invoiceIdentity['enabled'] == true;
    final identityVisible = _map(invoiceIdentity['visible_fields']);
    final money = _map(manifest['money']);
    final header = _map(manifest['header']);
    final footer = _map(manifest['footer']);
    final provisional = _map(manifest['provisional_document']);
    final rendererProfile = bundle.rendererProfile;
    final compactRows = const {'slim', 'slim2', 'arabic_compact'}.contains(rendererProfile);
    final originalArabic = rendererProfile == 'ar_receipt_58_original';
    final premium = rendererProfile.startsWith('premium_');
    final premiumMinimal = rendererProfile == 'premium_minimal';
    final premiumCompact = rendererProfile == 'premium_compact';
    final accent = switch (rendererProfile) {
      'premium_executive' => const PdfColor(.10, .16, .22),
      'premium_emerald' => const PdfColor(.02, .43, .34),
      'premium_minimal' => const PdfColor(.25, .29, .32),
      'premium_compact' => const PdfColor(.10, .36, .43),
      _ => PdfColors.grey700,
    };
    final width = _number(page['width_mm'], 80) * PdfPageFormat.mm;
    final height = _number(page['height_mm'], 297) * PdfPageFormat.mm;
    final margins = _map(page['margins_mm']);
    final format = PdfPageFormat(width, height);
    final symbol = money['currency_symbol']?.toString().trim();
    final currency = symbol?.isNotEmpty == true
        ? symbol!
        : money['currency_code']?.toString() ?? 'SAR';
    final decimals = (_number(money['decimal_places'], 2)).round();
    String amount(int value) =>
        '$currency ${(value / 100).toStringAsFixed(decimals)}';
    String label(String key, String fallback) {
      final value = labels[key]?.toString().trim() ?? '';
      return offlineInvoiceLabel(
        key,
        value,
        fallback,
        arabic: arabic,
        bilingual: bilingual,
      );
    }

    final nameAr = business['name_ar']?.toString().trim() ?? '';
    final nameEn = business['name_en']?.toString().trim() ?? '';
    final layoutBusinessName = arabic && nameAr.isNotEmpty
        ? nameAr
        : nameEn.isNotEmpty
        ? nameEn
        : business['name']?.toString() ?? '';
    final identityBusinessName = arabic
        ? invoiceIdentity['business_name_ar']?.toString().trim() ?? ''
        : invoiceIdentity['business_name_en']?.toString().trim() ?? '';
    final businessName = identityEnabled
        ? identityBusinessName.isNotEmpty
              ? identityBusinessName
              : invoiceIdentity['business_name']?.toString() ??
                    layoutBusinessName
        : layoutBusinessName.isNotEmpty
        ? layoutBusinessName
        : (fallbackBusinessName ?? 'Eazy POS');
    final vatNumber =
        invoiceIdentity['vat_number']?.toString().trim().isNotEmpty == true
        ? invoiceIdentity['vat_number'].toString().trim()
        : (fallbackVatNumber ?? '').trim();
    final address = _map(location['address']);
    final addressText = arabic
        ? address['override_ar']?.toString() ?? ''
        : address['override_en']?.toString() ?? '';
    final fallbackAddress = [
      address['landmark'],
      address['city'],
      address['state'],
      address['zip_code'],
      address['country'],
    ].where((value) => value?.toString().trim().isNotEmpty == true).join(', ');
    final identityAddress = arabic
        ? invoiceIdentity['address_ar']?.toString() ?? ''
        : invoiceIdentity['address_en']?.toString() ?? '';
    bool showIdentity(String field) =>
        !identityEnabled || identityVisible[field] != false;
    final logo = bundle.assets['logo'];
    final document = pw.Document();
    final theme = await PdfFonts.arabicTheme();
    document.addPage(
      pw.MultiPage(
        pageFormat: format,
        theme: theme,
        margin: pw.EdgeInsets.fromLTRB(
          _number(margins['left'], 2) * PdfPageFormat.mm,
          _number(margins['top'], 2) * PdfPageFormat.mm,
          _number(margins['right'], 2) * PdfPageFormat.mm,
          _number(margins['bottom'], 2) * PdfPageFormat.mm,
        ),
        build: (_) => [
          if (premium && !premiumMinimal)
            pw.Container(
              height: premiumCompact ? 4 : 7,
              margin: const pw.EdgeInsets.only(bottom: 8),
              decoration: pw.BoxDecoration(
                color: accent,
                borderRadius: pw.BorderRadius.circular(3),
              ),
            ),
          if (logo != null && visible['logo'] == true)
            pw.Center(
              child: pw.Image(
                pw.MemoryImage(logo),
                width: format.width < PdfPageFormat.a4.width ? 70 : 120,
                height: 70,
                fit: pw.BoxFit.contain,
              ),
            ),
          if (visible['business_name'] != false &&
              showIdentity('business_name'))
            PdfFonts.text(
              businessName,
              textAlign: pw.TextAlign.center,
              style: pw.TextStyle(fontSize: 18, fontWeight: pw.FontWeight.bold),
            ),
          if (visible['location_name'] == true)
            PdfFonts.text(
              location['name']?.toString() ?? '',
              textAlign: pw.TextAlign.center,
            ),
          if (showIdentity('vat_number') && vatNumber.isNotEmpty)
            PdfFonts.text(
              '${label('vat_number', 'VAT')}: $vatNumber',
              textAlign: pw.TextAlign.center,
              style: const pw.TextStyle(fontSize: 9),
            ),
          if (identityEnabled &&
              showIdentity('crn') &&
              invoiceIdentity['crn']?.toString().trim().isNotEmpty == true)
            PdfFonts.text(
              '${label('commercial_registration_number', 'CRN')}: ${invoiceIdentity['crn']}',
              textAlign: pw.TextAlign.center,
              style: const pw.TextStyle(fontSize: 9),
            ),
          if (identityEnabled &&
              showIdentity('phone') &&
              invoiceIdentity['phone']?.toString().trim().isNotEmpty == true)
            PdfFonts.text(
              '${label('phone', 'Phone')}: ${invoiceIdentity['phone']}',
              textAlign: pw.TextAlign.center,
              style: const pw.TextStyle(fontSize: 9),
            ),
          if (showIdentity('address') &&
              (identityAddress.isNotEmpty ||
                  addressText.isNotEmpty ||
                  fallbackAddress.isNotEmpty))
            PdfFonts.text(
              identityAddress.isNotEmpty
                  ? identityAddress
                  : addressText.isNotEmpty
                  ? addressText
                  : fallbackAddress,
              textAlign: pw.TextAlign.center,
              style: const pw.TextStyle(fontSize: 9),
            ),
          if (header['text']?.toString().trim().isNotEmpty == true)
            PdfFonts.text(
              header['text'].toString(),
              textAlign: pw.TextAlign.center,
            ),
          pw.SizedBox(height: premiumCompact ? 5 : 8),
          if (premium)
            pw.Container(
              width: double.infinity,
              padding: pw.EdgeInsets.symmetric(
                horizontal: 8,
                vertical: premiumCompact ? 5 : 7,
              ),
              decoration: pw.BoxDecoration(
                color: premiumMinimal ? PdfColors.grey100 : accent,
                border: premiumMinimal
                    ? pw.Border.all(color: accent, width: .7)
                    : null,
                borderRadius: pw.BorderRadius.circular(4),
              ),
              child: PdfFonts.bilingual(
                label('invoice_heading', 'PROVISIONAL INVOICE'),
                textAlign: pw.TextAlign.center,
                crossAxisAlignment: pw.CrossAxisAlignment.center,
                style: pw.TextStyle(
                  color: premiumMinimal ? accent : PdfColors.white,
                  fontSize: premiumCompact ? 11 : 13,
                  fontWeight: pw.FontWeight.bold,
                ),
              ),
            )
          else
            PdfFonts.bilingual(
              label('invoice_heading', 'PROVISIONAL INVOICE'),
              textAlign: pw.TextAlign.center,
              crossAxisAlignment: pw.CrossAxisAlignment.center,
              style: pw.TextStyle(fontSize: 14, fontWeight: pw.FontWeight.bold),
            ),
          pw.Divider(),
          _documentFact(label('invoice_number', 'Invoice'), sale.invoiceNo),
          _documentFact(
            label('date', 'Date'),
            sale.createdAt.toString().split('.').first,
          ),
          if (visible['customer'] != false)
            _documentFact(label('customer', 'Customer'), sale.customer.name),
          if (sale.customer.taxNumber?.isNotEmpty == true)
            _documentFact(
              label('client_tax', 'Customer VAT'),
              sale.customer.taxNumber!,
            ),
          _documentFact(
            label('payment', 'Payment'),
            _paymentLabel(sale.paymentMethod, arabic),
          ),
          pw.Divider(),
          if (compactRows)
            for (final item in sale.items)
              _line(
                '${item.quantity} × ${_itemName(item, arabic)}',
                amount(item.total),
              )
          else
          pw.Table(
            columnWidths: const {
              0: pw.FlexColumnWidth(2.7),
              1: pw.FlexColumnWidth(1.6),
              2: pw.FlexColumnWidth(1.8),
              3: pw.FlexColumnWidth(1.8),
            },
            border: originalArabic
                ? const pw.TableBorder(horizontalInside: pw.BorderSide(width: .3))
                : pw.TableBorder.all(
              width: premium ? .55 : .4,
              color: premium ? accent : PdfColors.black,
            ),
            children: [
              pw.TableRow(
                decoration: pw.BoxDecoration(
                  color: premium ? accent : PdfColors.grey200,
                ),
                children:
                    [
                          label('product', 'Product'),
                          label('quantity', 'Qty'),
                          label('unit_price', 'Unit price'),
                          label('line_subtotal', 'Total'),
                        ]
                        .map(
                          (value) => _offlineTableCell(
                            value,
                            bold: true,
                            color: premium ? PdfColors.white : null,
                          ),
                        )
                        .toList(),
              ),
              for (final item in sale.items)
                pw.TableRow(
                  children: [
                    _itemName(item, arabic),
                    item.quantity.toString(),
                    amount(item.unitPrice),
                    amount(item.total),
                  ].map((value) => _offlineTableCell(value)).toList(),
                ),
            ],
          ),
          pw.SizedBox(height: 8),
          _line(
            label('subtotal', 'Subtotal'),
            amount(sale.total - sale.tax + sale.discount),
          ),
          if (sale.discount != 0)
            _line(label('discount', 'Discount'), amount(sale.discount)),
          if (sale.tax != 0) _line(label('tax', 'Tax'), amount(sale.tax)),
          if (premium)
            pw.Container(
              margin: const pw.EdgeInsets.only(top: 5),
              padding: const pw.EdgeInsets.symmetric(
                horizontal: 7,
                vertical: 6,
              ),
              decoration: pw.BoxDecoration(
                color: premiumMinimal ? PdfColors.grey100 : accent,
                borderRadius: pw.BorderRadius.circular(4),
              ),
              child: _line(
                label('total', 'Total'),
                amount(sale.total),
                bold: true,
                color: premiumMinimal ? accent : PdfColors.white,
              ),
            )
          else
            _line(label('total', 'Total'), amount(sale.total), bold: true),
          if (_map(manifest['payments'])['visible'] == true)
            _line(label('paid', 'Paid'), amount(sale.total)),
          pw.SizedBox(height: 12),
          pw.Center(
            child: pw.BarcodeWidget(
              barcode: pw.Barcode.qrCode(),
              data: phaseOneQr ?? provisionalReceiptQrData(sale, businessName),
              width: 72,
              height: 72,
            ),
          ),
          pw.SizedBox(height: 8),
          PdfFonts.text(
            sale.status == 'final' && !sale.customer.isBusiness
                ? 'Simplified Tax invoice\nفاتورة ضريبة مبسطة'
                : _map(provisional['watermark'])[arabic ? 'ar' : 'en']?.toString() ??
                (arabic
                    ? 'فاتورة مؤقتة - بانتظار المزامنة'
                    : 'PROVISIONAL - PENDING SYNCHRONIZATION'),
            textAlign: pw.TextAlign.center,
            style: pw.TextStyle(fontSize: 8, fontWeight: pw.FontWeight.bold),
          ),
          if (footer['text']?.toString().trim().isNotEmpty == true) ...[
            pw.Divider(),
            PdfFonts.text(
              footer['text'].toString(),
              textAlign: pw.TextAlign.center,
            ),
          ],
        ],
      ),
    );
    return document.save();
  }

  static Map<String, dynamic> _map(dynamic value) =>
      value is Map ? Map<String, dynamic>.from(value) : const {};

  /// Keep ERP custom labels, supplementing English-only labels in bilingual
  /// layouts rather than tying the printed document to the UI language.
  static String offlineInvoiceLabel(
    String key,
    String value,
    String fallback, {
    required bool arabic,
    required bool bilingual,
  }) {
    const translations = {
      'invoice_heading': 'فاتورة مؤقتة',
      'invoice_number': 'رقم الفاتورة',
      'date': 'التاريخ',
      'customer': 'العميل',
      'client_tax': 'الرقم الضريبي للعميل',
      'payment': 'الدفع',
      'product': 'المنتج',
      'quantity': 'الكمية',
      'unit_price': 'سعر الوحدة',
      'line_subtotal': 'الإجمالي',
      'subtotal': 'المجموع الفرعي',
      'discount': 'الخصم',
      'tax': 'الضريبة',
      'total': 'الإجمالي',
      'paid': 'المدفوع',
    };
    final text = value.isEmpty ? fallback : value;
    if (!arabic || PdfFonts.containsArabic(text)) return text;
    final translated = translations[key];
    if (translated == null) return text;
    if (bilingual) return '$text / $translated';
    // Preserve non-default custom labels; these must be translated in ERP.
    return value.isEmpty || value == fallback
        ? translated
        : '$text / $translated';
  }

  static pw.Widget _offlineTableCell(
    String value, {
    bool bold = false,
    PdfColor? color,
  }) => pw.Padding(
    padding: const pw.EdgeInsets.all(3),
    child: PdfFonts.bilingual(
      value,
      style: pw.TextStyle(
        color: color,
        fontSize: 8,
        fontWeight: bold ? pw.FontWeight.bold : pw.FontWeight.normal,
      ),
    ),
  );

  static double _number(dynamic value, double fallback) =>
      value is num ? value.toDouble() : double.tryParse('$value') ?? fallback;

  static pw.Widget _line(
    String label,
    String value, {
    bool bold = false,
    PdfColor? color,
  }) => pw.Padding(
    padding: const pw.EdgeInsets.symmetric(vertical: 2),
    child: pw.Row(
      children: [
        pw.Expanded(
          child: PdfFonts.bilingual(
            label,
            style: pw.TextStyle(
              color: color,
              fontWeight: bold ? pw.FontWeight.bold : pw.FontWeight.normal,
            ),
          ),
        ),
        pw.SizedBox(width: 8),
        PdfFonts.text(
          value,
          style: pw.TextStyle(
            color: color,
            fontWeight: bold ? pw.FontWeight.bold : pw.FontWeight.normal,
          ),
        ),
      ],
    ),
  );

  static pw.Widget _receiptItem(CartLine item, bool arabic) => pw.Padding(
    padding: const pw.EdgeInsets.symmetric(vertical: 2),
    child: pw.Row(
      children: [
        pw.Expanded(child: PdfFonts.text(_itemName(item, arabic))),
        pw.SizedBox(width: 8),
        pw.Text('${item.quantity} x ${_money(item.unitPrice)}'),
      ],
    ),
  );

  static pw.Widget _detailedTableHeader(bool arabic) => pw.Container(
    color: PdfColors.grey200,
    padding: const pw.EdgeInsets.symmetric(horizontal: 5, vertical: 4),
    child: pw.Row(
      children: [
        pw.Expanded(
          flex: 4,
          child: PdfFonts.text(
            arabic ? 'المنتج' : 'Product',
            style: pw.TextStyle(fontWeight: pw.FontWeight.bold),
          ),
        ),
        pw.Expanded(
          child: PdfFonts.text(
            arabic ? 'الكمية' : 'Qty',
            textAlign: pw.TextAlign.center,
          ),
        ),
        pw.Expanded(
          flex: 2,
          child: PdfFonts.text(
            arabic ? 'السعر' : 'Unit price',
            textAlign: pw.TextAlign.right,
          ),
        ),
        pw.Expanded(
          flex: 2,
          child: PdfFonts.text(
            arabic ? 'الإجمالي' : 'Line total',
            textAlign: pw.TextAlign.right,
          ),
        ),
      ],
    ),
  );

  static pw.Widget _detailedReceiptItem(
    CartLine item,
    bool arabic,
  ) => pw.Container(
    padding: const pw.EdgeInsets.symmetric(horizontal: 5, vertical: 5),
    decoration: const pw.BoxDecoration(
      border: pw.Border(bottom: pw.BorderSide(width: .35)),
    ),
    child: pw.Row(
      children: [
        pw.Expanded(flex: 4, child: PdfFonts.text(_itemName(item, arabic))),
        pw.Expanded(
          child: pw.Text('${item.quantity}', textAlign: pw.TextAlign.center),
        ),
        pw.Expanded(
          flex: 2,
          child: pw.Text(_money(item.unitPrice), textAlign: pw.TextAlign.right),
        ),
        pw.Expanded(
          flex: 2,
          child: pw.Text(_money(item.total), textAlign: pw.TextAlign.right),
        ),
      ],
    ),
  );

  static String _money(int minorUnits) =>
      'SAR ${(minorUnits / 100).toStringAsFixed(2)}';

  static String _itemName(CartLine item, bool arabic) {
    final modifiers = item.modifiers
        .map(
          (modifier) =>
              '+ ${modifier.quantity > 1 ? '${modifier.quantity}× ' : ''}${modifier.name}',
        )
        .join('\n');
    final product = item.product.displayName(arabic);
    return modifiers.isEmpty ? product : '$product\n$modifiers';
  }

  static String _paymentLabel(String method, bool arabic) {
    if (!arabic) return method.toUpperCase();
    return switch (method.toLowerCase()) {
      'cash' => 'نقدي',
      'card' => 'بطاقة',
      'credit' => 'آجل',
      'bank' || 'bank transfer' => 'تحويل بنكي',
      _ => method,
    };
  }

  static pw.Widget _documentFact(String label, String value) => pw.Padding(
    padding: const pw.EdgeInsets.symmetric(vertical: 1),
    child: pw.Row(
      children: [
        PdfFonts.bilingual(label),
        pw.SizedBox(width: 5),
        pw.Expanded(
          child: PdfFonts.bilingual(
            value,
            textAlign: pw.TextAlign.right,
            crossAxisAlignment: pw.CrossAxisAlignment.end,
          ),
        ),
      ],
    ),
  );

  static Future<bool> printSample(PrinterSettings settings) =>
      Printing.layoutPdf(
        name: 'Eazy POS ${settings.profileKey} test',
        format: formatFor(settings.paperSizes[settings.profileKey] ?? '80mm'),
        onLayout: (format) => sample(settings, format),
      );

  static Future<bool> printSampleTo(
    PrinterSettings settings, {
    Printer? printer,
    Iterable<Printer>? printers,
  }) async {
    final format = formatFor(
      settings.paperSizes[settings.profileKey] ?? '80mm',
    );
    final bytes = await sample(settings, format);
    return printPdfBytes(
      bytes,
      name: 'Eazy POS ${settings.profileKey} test',
      printer: printer,
      printers: printers,
      format: format,
    );
  }

  static Future<bool> previewSample(PrinterSettings settings) async {
    final format = formatFor(
      settings.paperSizes[settings.profileKey] ?? '80mm',
    );
    final bytes = await sample(settings, format);
    return previewPdfBytes(
      bytes,
      name: 'Eazy POS ${settings.profileKey} test.pdf',
      format: format,
    );
  }

  static Future<bool> printReceipt(
    Sale sale,
    String businessName,
    PrinterSettings settings, {
    bool arabic = false,
  }) async {
    final format = formatFor(
      settings.paperSizes[sale.customer.isBusiness
              ? 'billing-business'
              : 'billing-retail'] ??
          '80mm',
    );
    return Printing.layoutPdf(
      name: 'Invoice ${sale.invoiceNo}',
      format: format,
      onLayout: (requested) =>
          receipt(sale, businessName, settings, requested, arabic: arabic),
    );
  }

  static Future<bool> printReceiptTo(
    Sale sale,
    String businessName,
    PrinterSettings settings, {
    Printer? printer,
    Iterable<Printer>? printers,
    bool arabic = false,
  }) async {
    final profile = sale.customer.isBusiness
        ? 'billing-business'
        : 'billing-retail';
    final format = formatFor(settings.paperSizes[profile] ?? '80mm');
    final bytes = await receipt(
      sale,
      businessName,
      settings,
      format,
      arabic: arabic,
    );
    return printPdfBytes(
      bytes,
      name: 'Invoice ${sale.invoiceNo}',
      printer: printer,
      printers: printers,
      format: format,
    );
  }

  static Future<bool> previewReceipt(
    Sale sale,
    String businessName,
    PrinterSettings settings, {
    bool arabic = false,
  }) async {
    final profile = sale.customer.isBusiness
        ? 'billing-business'
        : 'billing-retail';
    final format = formatFor(settings.paperSizes[profile] ?? '80mm');
    final bytes = await receipt(
      sale,
      businessName,
      settings,
      format,
      arabic: arabic,
    );
    return previewPdfBytes(
      bytes,
      name: 'Invoice ${sale.invoiceNo}.pdf',
      format: format,
    );
  }

  static PdfPageFormat kitchenFormat(String template) => switch (template) {
    'a4' => PdfPageFormat.a4,
    'offline_demo' => PdfPageFormat(
      80 * PdfPageFormat.mm,
      160 * PdfPageFormat.mm,
    ),
    _ => PdfPageFormat(80 * PdfPageFormat.mm, 260 * PdfPageFormat.mm),
  };

  // A shared right-hand column keeps quantities and subordinate markers
  // aligned, even when the Arabic or bilingual description wraps.
  static Future<pw.Font>? _ticketArabic;

  static pw.Widget _ticketLine(
    String label,
    String marker, {
    required pw.Font? arabic,
    bool primary = false,
    bool note = false,
  }) {
    final style = pw.TextStyle(
      fontSize: primary ? 14.5 : 11,
      fontWeight: pw.FontWeight.normal,
    );
    final text = PdfFonts.bilingual(
      label,
      arabicOverride: arabic,
      style: style,
      textAlign: pw.TextAlign.right,
      crossAxisAlignment: pw.CrossAxisAlignment.end,
    );
    return pw.Padding(
      padding: pw.EdgeInsets.only(top: primary ? 0 : 1.5),
      child: pw.Row(
        crossAxisAlignment: pw.CrossAxisAlignment.center,
        children: [
          pw.Expanded(
            child: pw.Align(
              alignment: pw.Alignment.topRight,
              child: note
                  ? pw.Transform(
                      transform: Matrix4.identity()..setEntry(0, 1, 0.16),
                      alignment: pw.Alignment.center,
                      child: text,
                    )
                  : text,
            ),
          ),
          pw.SizedBox(width: 4),
          pw.ConstrainedBox(
            constraints: const pw.BoxConstraints(minWidth: 20, maxWidth: 70),
            child: pw.Text(
              marker,
              textAlign: pw.TextAlign.right,
              style: primary ? style.copyWith(fontWeight: pw.FontWeight.bold) : style,
            ),
          ),
        ],
      ),
    );
  }

  /// Builds a platform-independent ticket from the durable structured payload.
  /// This avoids HTML/WebView differences on Windows and keeps Arabic shaping
  /// available through the app's embedded PDF font.
  static Future<Uint8List> kitchenTicket(
    KitchenPrintJob job, {
    String? offlineMetadata,
  }) async {
    final format = job.template == 'offline_demo'
        ? PdfPageFormat(
            80 * PdfPageFormat.mm,
            (100 + job.items.length * 30) * PdfPageFormat.mm,
          )
        : kitchenFormat(job.template);
    final theme = await PdfFonts.arabicTheme();
    final document = pw.Document();
    final isLarge = job.template == 'large_text';
    final isOfflineDemo = job.template == 'offline_demo';
    final baseSize = isLarge
        ? 15.0
        : isOfflineDemo
        ? 7.5
        : 10.0;
    final business = _htmlClassText(job.htmlContent, 'kitchen-order__business');
    final invoiceNumber = _htmlClassText(
      job.htmlContent,
      'kitchen-order__number',
    );
    final metadata =
        offlineMetadata ??
        _htmlClassText(job.htmlContent, 'kitchen-order__meta');
    final foodPreparation = job.template == 'food_preparation';
    final compact = job.template == 'thermal' && job.id == 'offline';
    final ticketArabic = compact && FontPreferences.current.value.arabic == null
        ? await (_ticketArabic ??= rootBundle
              .load(FontPreferences.asset('NotoSansArabic', false))
              .then(pw.Font.ttf))
        : null;
    final details = metadata
        .split('\n')
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toList();
    final shortDetails =
        details.length == 2 &&
        RegExp(r'^\d{4}-\d\d-\d\d \d\d:\d\d$').hasMatch(details.first) &&
        details.last.length <= 20;
    final reference = invoiceNumber.isEmpty
        ? '#${job.transactionId}'
        : invoiceNumber;
    document.addPage(
      pw.MultiPage(
        pageFormat: format,
        theme: theme,
        margin: compact
            ? const pw.EdgeInsets.symmetric(horizontal: 10, vertical: 4)
            : pw.EdgeInsets.all(
                job.template == 'a4'
                    ? 32
                    : isOfflineDemo
                    ? 7
                    : 10,
              ),
        build: (_) => [
          if (business.isNotEmpty)
            PdfFonts.text(
              business,
              textAlign: foodPreparation
                  ? pw.TextAlign.left
                  : pw.TextAlign.center,
              style: pw.TextStyle(
                fontSize: isLarge
                    ? 23
                    : job.template == 'a4'
                    ? 26
                    : isOfflineDemo
                    ? 11
                    : 18,
                fontWeight: pw.FontWeight.bold,
              ),
            ),
          if (compact)
            pw.Center(
              child: pw.Text(
                'KOT  $reference',
                style: pw.TextStyle(
                  fontSize: 17,
                  fontWeight: pw.FontWeight.bold,
                ),
              ),
            )
          else ...[
            pw.Text(
              'KITCHEN ORDER',
              textAlign: foodPreparation
                  ? pw.TextAlign.left
                  : pw.TextAlign.center,
              style: pw.TextStyle(
                fontSize: isLarge
                    ? 22
                    : isOfflineDemo
                    ? 10
                    : 17,
                fontWeight: pw.FontWeight.bold,
              ),
            ),
            pw.SizedBox(height: 4),
            pw.Text(
              reference,
              textAlign: foodPreparation
                  ? pw.TextAlign.left
                  : pw.TextAlign.center,
              style: pw.TextStyle(
                fontSize: isLarge
                    ? 29
                    : job.template == 'a4'
                    ? 28
                    : isOfflineDemo
                    ? 15
                    : 22,
                fontWeight: pw.FontWeight.bold,
              ),
            ),
          ],
          if (compact) ...[
            if (shortDetails)
              pw.Row(
                mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                children: [
                  pw.Text(
                    details.first,
                    style: const pw.TextStyle(fontSize: 9),
                  ),
                  pw.SizedBox(width: 5),
                  pw.Expanded(
                    child: PdfFonts.text(
                      details.last,
                      textAlign: pw.TextAlign.right,
                      style: const pw.TextStyle(fontSize: 9),
                    ),
                  ),
                ],
              )
            else
              for (final line in details)
                pw.Center(
                  child: PdfFonts.text(
                    line,
                    textAlign: pw.TextAlign.center,
                    style: const pw.TextStyle(fontSize: 9),
                  ),
                ),
            pw.Divider(height: 9, thickness: 0.85),
          ] else ...[
            pw.Divider(borderStyle: pw.BorderStyle.dashed),
            if (metadata.isNotEmpty) ...[
              for (final line in metadata.split('\n'))
                if (line.trim().isNotEmpty)
                  PdfFonts.bilingual(
                    line.trim(),
                    style: pw.TextStyle(fontSize: baseSize - 1),
                    textAlign: pw.TextAlign.center,
                    crossAxisAlignment: pw.CrossAxisAlignment.center,
                  ),
              pw.Divider(borderStyle: pw.BorderStyle.dashed),
            ],
          ],
          for (final (index, item) in job.items.indexed) ...[
            if (compact) ...[
              _ticketLine(
                item.productName,
                'x ${_quantity(item.quantity)}',
                arabic: ticketArabic,
                primary: true,
              ),
              if (item.variation?.trim().isNotEmpty == true)
                _ticketLine(item.variation!.trim(), '', arabic: ticketArabic),
              for (final modifier in item.modifiers)
                _ticketLine(
                  modifier.productName,
                  modifier.quantity == 1 ? '' : '+${_quantity(modifier.quantity)}',
                  arabic: ticketArabic,
                ),
              if (item.note?.trim().isNotEmpty == true)
                _ticketLine(item.note!.trim(), '***', arabic: ticketArabic, note: true),
            ] else ...[
              pw.Row(
                crossAxisAlignment: pw.CrossAxisAlignment.start,
                children: [
                  pw.SizedBox(
                    width: isLarge ? 48 : 35,
                    child: pw.Text(
                      '${_quantity(item.quantity)}×',
                      style: pw.TextStyle(
                        fontSize: baseSize + 2,
                        fontWeight: pw.FontWeight.bold,
                      ),
                    ),
                  ),
                  pw.Expanded(
                    child: pw.Column(
                      crossAxisAlignment: pw.CrossAxisAlignment.start,
                      children: [
                        PdfFonts.bilingual(
                          item.productName,
                          style: pw.TextStyle(
                            fontSize: baseSize + 2,
                            fontWeight: pw.FontWeight.bold,
                          ),
                        ),
                        if (item.variation?.trim().isNotEmpty == true)
                          PdfFonts.bilingual(
                            item.variation!.trim(),
                            style: pw.TextStyle(
                              fontSize: baseSize + 1,
                              fontWeight: pw.FontWeight.bold,
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
              if (item.note?.trim().isNotEmpty == true)
                pw.Padding(
                  padding: const pw.EdgeInsets.fromLTRB(6, 2, 14, 3),
                  child: pw.Row(
                    crossAxisAlignment: pw.CrossAxisAlignment.end,
                    children: [
                      pw.Expanded(
                        child: pw.Transform(
                          transform: Matrix4.identity()..setEntry(0, 1, 0.16),
                          alignment: pw.Alignment.center,
                          child: PdfFonts.text(
                            item.note!.trim(),
                            textAlign: pw.TextAlign.right,
                            style: pw.TextStyle(fontSize: baseSize + 2),
                          ),
                        ),
                      ),
                      pw.SizedBox(width: 5),
                      pw.Text(
                        '***',
                        style: pw.TextStyle(fontSize: baseSize + 2),
                      ),
                    ],
                  ),
                ),
              for (final modifier in item.modifiers)
                pw.Padding(
                  padding: const pw.EdgeInsets.only(left: 12, top: 2),
                  child: pw.Row(
                    crossAxisAlignment: pw.CrossAxisAlignment.start,
                    children: [
                      pw.Text(
                        '+ ${_quantity(modifier.quantity)}× ',
                        style: pw.TextStyle(fontSize: baseSize),
                      ),
                      pw.Expanded(
                        // Keep RTL modifiers beside their quantity and inside
                        // the PSF-307 printable width, like the parent item.
                        child: offlineMetadata != null
                            ? pw.Padding(
                                padding: pw.EdgeInsets.only(
                                  right: 7 * PdfPageFormat.mm,
                                ),
                                child: pw.Column(
                                  crossAxisAlignment:
                                      pw.CrossAxisAlignment.start,
                                  children: [
                                    PdfFonts.bilingual(
                                      modifier.productName,
                                      textAlign: pw.TextAlign.left,
                                      style: pw.TextStyle(fontSize: baseSize),
                                    ),
                                  ],
                                ),
                              )
                            : PdfFonts.bilingual(
                                modifier.productName,
                                style: pw.TextStyle(fontSize: baseSize),
                              ),
                      ),
                    ],
                  ),
                ),
            ],
            if (item.serviceStaff?.trim().isNotEmpty == true)
              pw.Text(
                'Staff: ${item.serviceStaff}',
                style: pw.TextStyle(fontSize: baseSize - 1),
              ),
            if (!compact || index + 1 < job.items.length)
              pw.Divider(
                height: compact ? 9 : null,
                thickness: compact ? 0.55 : null,
              ),
          ],
          if (!compact)
            pw.Text(
              'Printer: ${job.printer.name} · Job ${job.id}',
              textAlign: pw.TextAlign.center,
              style: pw.TextStyle(fontSize: baseSize - 2),
            ),
        ],
      ),
    );
    return document.save();
  }

  static String _quantity(double value) => value == value.roundToDouble()
      ? value.toInt().toString()
      : value.toStringAsFixed(2);

  static String _htmlClassText(String html, String className) {
    if (html.isEmpty) return '';
    final match = RegExp(
      '<[^>]*class=["\'][^"\']*\\b${RegExp.escape(className)}\\b[^"\']*["\'][^>]*>([\\s\\S]*?)</[^>]+>',
      caseSensitive: false,
    ).firstMatch(html);
    if (match == null) return '';
    return (match.group(1) ?? '')
        .replaceAll(RegExp(r'<br\s*/?>', caseSensitive: false), '\n')
        .replaceAll(RegExp(r'</(div|span|p)>', caseSensitive: false), '\n')
        .replaceAll(RegExp(r'<[^>]+>'), '')
        .replaceAll('&nbsp;', ' ')
        .replaceAll('&middot;', '·')
        .replaceAll('&amp;', '&')
        .replaceAll(RegExp(r'[ \t]+'), ' ')
        .replaceAll(RegExp(r'\n\s*\n+'), '\n')
        .trim();
  }

  static bool get _usesExternalWindowsPreview =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.windows;
}
