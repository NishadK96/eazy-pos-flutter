import 'dart:typed_data';

import 'package:flutter/services.dart' show rootBundle;
import 'package:image/image.dart' as img;
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../../../core/utils/pdf_fonts.dart';

class IssuedReceiptFieldError implements Exception {
  const IssuedReceiptFieldError(this.field);

  final String field;
}

/// Renders the saved Connector snapshot without consulting the cart or
/// rebuilding any fiscal values.
abstract final class IssuedArabicReceipt {
  static Future<pw.Font>? _arabicFont;
  static Future<pw.Font>? _arabicBoldFont;

  static Map<String, dynamic> _object(Object? value) =>
      value is Map<String, dynamic> ? value : const {};

  static String _formatOfficialTax(Map<String, dynamic> receipt) {
    final amounts = _object(receipt['amounts']);
    final minor = amounts['total_tax_minor'];
    if (minor is! int) {
      throw const IssuedReceiptFieldError('amounts.total_tax_minor');
    }
    if (amounts['scale'] != 2) {
      throw const IssuedReceiptFieldError('amounts.scale');
    }
    final currency = receipt['currency_code'];
    if (currency is! String || !RegExp(r'^[A-Z]{3}$').hasMatch(currency)) {
      throw const IssuedReceiptFieldError('currency_code');
    }
    final magnitude = minor.abs();
    return '${minor < 0 ? '-' : ''}${magnitude ~/ 100}.'
        '${(magnitude % 100).toString().padLeft(2, '0')} $currency';
  }

  static bool supports(Map<String, dynamic> receipt, String layoutId) {
    final manifest = _object(receipt['layout']);
    final layout = _object(manifest['layout']);
    return receipt['schema_version'] == '1.0' &&
        receipt['state'] == 'ready' &&
        receipt['fiscal_mode'] == 'simplified' &&
        layout['source_design'] == 'arabic-simple-80mm' &&
        layout['id'].toString() == layoutId &&
        manifest['assets'] is List &&
        (manifest['assets'] as List).every(
          (asset) =>
              asset is Map &&
              asset['id'] == 'logo' &&
              const ['image/png', 'image/jpeg'].contains(asset['mime_type']),
        );
  }

  static Future<Uint8List> pdf(
    Map<String, dynamic> receipt, {
    Uint8List? logo,
    void Function()? onLogoOmitted,
  }) async {
    final printed = _object(receipt['printed']);
    final identity = _object(printed['invoice_identity']);
    final visibility = _object(identity['show']);
    final fiscal = _object(receipt['fiscal']);
    final qr = fiscal['qr_payload'];
    final lines = printed['lines'];
    if (fiscal['qr_encoding'] != 'zatca_tlv_base64') {
      throw const IssuedReceiptFieldError('fiscal.qr_encoding');
    }
    if (qr is! String || qr.trim().isEmpty) {
      throw const IssuedReceiptFieldError('fiscal.qr_payload');
    }
    if (lines is! List || lines.isEmpty) {
      throw const IssuedReceiptFieldError('printed.lines');
    }
    final total = printed['total'];
    if (total is! String || total.trim().isEmpty) {
      throw const IssuedReceiptFieldError('printed.total');
    }
    final printedTax = printed['total_tax'];
    final tax = printedTax is String && printedTax.trim().isNotEmpty
        ? printedTax
        : _formatOfficialTax(receipt);
    final invoiceNo = receipt['official_invoice_no'];
    if (invoiceNo is! String || invoiceNo.trim().isEmpty) {
      throw const IssuedReceiptFieldError('official_invoice_no');
    }
    if (invoiceNo != printed['invoice_no']) {
      throw const IssuedReceiptFieldError('printed.invoice_no_mismatch');
    }
    final tenders = receipt['tenders'];
    if (tenders is! List) {
      throw const IssuedReceiptFieldError('tenders');
    }

    pw.ImageImage? logoImage;
    if (logo != null) {
      try {
        final decoded = img.decodeImage(logo);
        if (decoded != null) logoImage = pw.ImageImage(decoded);
      } catch (_) {
        // The optional logo cannot prevent a ready receipt from printing.
      }
      if (logoImage == null) onLogoOmitted?.call();
    }

    final document = pw.Document(theme: await PdfFonts.arabicTheme());
    final arabicFont = await (_arabicFont ??= rootBundle
        .load('assets/fonts/Almarai-Regular.ttf')
        .then(pw.Font.ttf));
    final arabicBoldFont = await (_arabicBoldFont ??= rootBundle
        .load('assets/fonts/Almarai-Bold.ttf')
        .then(pw.Font.ttf));
    pw.Widget label(Object? value, {bool bold = true, double size = 10}) {
      final textStyle = pw.TextStyle(
        fontSize: size,
        color: PdfColors.black,
        fontWeight: bold ? pw.FontWeight.bold : pw.FontWeight.normal,
      );
      final text = (value?.toString() ?? '').replaceAll('﷼', ' ريال');
      final runs = _directionalRuns(text);
      pw.Widget render(String run) => PdfFonts.containsArabic(run)
          ? pw.Text(
              run,
              textDirection: pw.TextDirection.rtl,
              style: textStyle.copyWith(
                font: bold ? arabicBoldFont : arabicFont,
              ),
            )
          : PdfFonts.text(run, style: textStyle);
      if (runs.length < 2) return render(text);
      return pw.Wrap(
        spacing: 3,
        children: [for (final run in runs) render(run)],
      );
    }

    pw.Widget row(Object? name, Object? value, {double size = 10}) =>
        pw.Padding(
          padding: const pw.EdgeInsets.symmetric(vertical: 3),
          child: pw.Row(
            mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
            children: [
              pw.Flexible(child: label(name, size: size)),
              pw.SizedBox(width: 4),
              pw.Flexible(
                child: pw.Align(
                  alignment: pw.Alignment.centerRight,
                  child: label(value, size: size),
                ),
              ),
            ],
          ),
        );

    pw.Widget heading(String ar, String en) =>
        pw.Column(children: [label(ar, size: 9), label(en, size: 9)]);
    pw.Widget itemRow(List<pw.Widget> cells) => pw.Padding(
      padding: const pw.EdgeInsets.symmetric(vertical: 3),
      child: pw.Row(
        crossAxisAlignment: pw.CrossAxisAlignment.start,
        children: [
          for (var i = 0; i < cells.length; i++)
            pw.Expanded(
              flex: const [28, 18, 24, 17, 43][i],
              child: pw.Center(child: cells[i]),
            ),
        ],
      ),
    );
    pw.Widget line(Map<String, dynamic> item, {int? position}) => itemRow([
      label(item['line_total'], size: 9),
      label(item['tax'], size: 9),
      label(item['unit_price_exc_tax'], size: 9),
      label(item['quantity'], size: 9),
      label(
        "${position == null ? '' : '$position '}${item['name']} ${item['variation'] ?? ''}",
      ),
    ]);
    pw.Widget centered(Object? value) => pw.Center(child: label(value));
    final issuedAt = RegExp(
      r'^(\d{4})-(\d{2})-(\d{2})T(\d{2}:\d{2}:\d{2})',
    ).firstMatch(receipt['issue_datetime']?.toString() ?? '');

    document.addPage(
      pw.Page(
        pageFormat: PdfPageFormat.roll80,
        margin: const pw.EdgeInsets.all(9),
        build: (_) => pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.stretch,
          children: [
            if (logoImage != null)
              pw.Center(
                child: pw.Image(
                  logoImage,
                  width: 100,
                  height: 52,
                  fit: pw.BoxFit.contain,
                ),
              ),
            for (final field in [
              'business_name',
              'vat_number',
              'crn',
              'phone',
              'address',
            ])
              if (visibility[field] == true) ...[
                if (field == 'vat_number') ...[
                  centered(
                    printed['document_title_ar'] ?? 'فاتورة ضريبية مبسطة',
                  ),
                  centered(
                    printed['document_title_en'] ?? 'SIMPLIFIED TAX INVOICE',
                  ),
                  centered('VAT الرقم الضريبي'),
                ],
                pw.Center(
                  child: label(switch (field) {
                    'business_name' =>
                      identity['business_name_ar'] ?? identity[field],
                    'address' => identity['address_ar'] ?? identity[field],
                    'crn' => '${identity[field]} CRN السجل التجاري',
                    'phone' => '${identity[field]} Tel الهاتف',
                    _ => identity[field],
                  }),
                ),
              ],
            pw.Divider(),
            centered('$invoiceNo Invoice No. رقم الفاتورة'),
            centered(
              issuedAt == null
                  ? printed['invoice_date']
                  : '${issuedAt[3]}/${issuedAt[2]}/${issuedAt[1]} Date تاريخ الفاتورة',
            ),
            if (issuedAt != null) centered('${issuedAt[4]} Time وقت البيع'),
            if (printed['added_by'] case final String cashier
                when cashier.trim().isNotEmpty)
              centered('$cashier Cashier البائع'),
            pw.Divider(),
            if (printed['customer_display_name']?.toString().isNotEmpty == true)
              centered("${printed['customer_display_name']} Cust العميل"),
            pw.Divider(),
            itemRow([
              heading('الإجمالي', 'Total'),
              heading('الضريبة', 'Tax'),
              heading('السعر', 'Price'),
              heading('الكمية', 'Qty'),
              heading('المنتج', 'Item #'),
            ]),
            for (final (index, raw) in lines.indexed) ...[
              line(_object(raw), position: index + 1),
              if (_object(raw)['modifiers'] case final List modifiers)
                for (final modifier in modifiers)
                  pw.Padding(
                    padding: const pw.EdgeInsets.only(left: 10),
                    child: line(_object(modifier)),
                  ),
            ],
            pw.Divider(),
            centered('${lines.length} عدد الأصناف'),
            row(printed['subtotal_exc_tax'], 'Sub السعر'),
            row(printed['discount'], 'Disc الخصم'),
            row(tax, 'VAT الضريبة'),
            pw.Divider(),
            row(total, 'Total الإجمالي شامل الضريبة', size: 12),
            for (final raw in tenders)
              if (_object(raw)['amount_minor'] case final int minor)
                row(
                  _object(raw)['is_change'] == true
                      ? 'الباقي / Change'
                      : _object(raw)['method'],
                  '${minor < 0 ? '-' : ''}${minor.abs() ~/ 100}.'
                  '${(minor.abs() % 100).toString().padLeft(2, '0')} '
                  '${receipt['currency_code']}',
                ),
            pw.SizedBox(height: 8),
            pw.Center(
              child: pw.Padding(
                padding: const pw.EdgeInsets.all(8),
                child: pw.BarcodeWidget(
                  barcode: pw.Barcode.qrCode(),
                  data: qr,
                  width: 90,
                  height: 90,
                ),
              ),
            ),
            pw.Divider(),
            centered('شكراً لتعاملكم معنا'),
          ],
        ),
      ),
    );
    return document.save();
  }

  // The PDF renderer applies a single direction per text widget. Keep
  // Latin words and complete numeric groups out of Arabic text widgets.
  static List<String> _directionalRuns(String text) {
    final tokens = RegExp(r'\S+').allMatches(text);
    final runs = <String>[];
    bool? rtl;
    for (final match in tokens) {
      final token = match.group(0)!;
      final isRtl = PdfFonts.containsArabic(token);
      if (rtl == isRtl) {
        runs[runs.length - 1] += ' $token';
      } else {
        runs.add(token);
        rtl = isRtl;
      }
    }
    return runs;
  }
}
