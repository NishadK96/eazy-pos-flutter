import 'dart:typed_data';

import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../../../core/utils/pdf_fonts.dart';

/// Renders the saved Connector snapshot without consulting the cart or
/// rebuilding any fiscal values.
abstract final class IssuedArabicReceipt {
  static Map<String, dynamic> _object(Object? value) =>
      value is Map<String, dynamic> ? value : const {};

  static bool supports(Map<String, dynamic> receipt, String layoutId) {
    final manifest = _object(receipt['layout']);
    final layout = _object(manifest['layout']);
    return receipt['schema_version'] == '1.0' &&
        receipt['state'] == 'ready' &&
        receipt['fiscal_mode'] == 'simplified' &&
        layout['source_design'] == 'arabic-simple-80mm' &&
        layout['id'].toString() == layoutId &&
        manifest['assets'] is List &&
        (manifest['assets'] as List).every((asset) =>
            asset is Map &&
            asset['id'] == 'logo' &&
            const ['image/png', 'image/jpeg'].contains(asset['mime_type']));
  }

  static Future<Uint8List> pdf(Map<String, dynamic> receipt, {Uint8List? logo}) async {
    final printed = _object(receipt['printed']);
    final identity = _object(printed['invoice_identity']);
    final visibility = _object(identity['show']);
    final fiscal = _object(receipt['fiscal']);
    final qr = fiscal['qr_payload'];
    final lines = printed['lines'];
    if (fiscal['qr_encoding'] != 'zatca_tlv_base64' ||
        qr is! String ||
        qr.isEmpty ||
        lines is! List ||
        lines.isEmpty ||
        printed['total'] is! String ||
        printed['total_tax'] is! String ||
        receipt['official_invoice_no'] != printed['invoice_no']) {
      throw const FormatException('Incomplete issued receipt snapshot.');
    }

    final document = pw.Document(theme: await PdfFonts.arabicTheme());
    pw.Widget label(Object? value) => PdfFonts.text(
      value?.toString() ?? '',
      style: const pw.TextStyle(fontSize: 8),
    );
    pw.Widget row(Object? name, Object? value) => pw.Padding(
      padding: const pw.EdgeInsets.symmetric(vertical: 2),
      child: pw.Row(
        mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
        children: [
          pw.Flexible(child: label(name)),
          label(value),
        ],
      ),
    );

    pw.Widget line(Map<String, dynamic> item) => row(
      "${item['quantity']} × ${item['name']} ${item['variation'] ?? ''}",
      item['line_total'],
    );

    document.addPage(
      pw.Page(
        pageFormat: PdfPageFormat.roll80,
        margin: const pw.EdgeInsets.all(9),
        build: (_) => pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.stretch,
          children: [
            if (logo != null)
              pw.Center(child: pw.Image(pw.MemoryImage(logo), width: 100, height: 52, fit: pw.BoxFit.contain)),
            for (final field in [
              'business_name',
              'vat_number',
              'crn',
              'phone',
              'address',
            ])
              if (visibility[field] == true)
                pw.Center(
                  child: label(switch (field) {
                    'business_name' =>
                      identity['business_name_ar'] ?? identity[field],
                    'address' => identity['address_ar'] ?? identity[field],
                    'vat_number' => 'VAT ${identity[field]}',
                    _ => identity[field],
                  }),
                ),
            pw.Divider(),
            row(printed['document_title_ar'], receipt['official_invoice_no']),
            row('التاريخ / Date', printed['invoice_date']),
            if (printed['customer_display_name']?.toString().isNotEmpty == true)
              row('العميل / Customer', printed['customer_display_name']),
            pw.Divider(),
            for (final raw in lines) ...[
              line(_object(raw)),
              if (_object(raw)['modifiers'] case final List modifiers)
                for (final modifier in modifiers)
                  pw.Padding(
                    padding: const pw.EdgeInsets.only(left: 10),
                    child: line(_object(modifier)),
                  ),
            ],
            pw.Divider(),
            row('قبل الضريبة / Subtotal', printed['subtotal_exc_tax']),
            if (_object(receipt['amounts'])['order_discount_minor'] != 0)
              row('الخصم / Discount', printed['discount']),
            row('الضريبة / VAT', printed['total_tax']),
            row('الإجمالي / Total', printed['total']),
            for (final raw in receipt['tenders'] as List)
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
              child: pw.BarcodeWidget(
                barcode: pw.Barcode.qrCode(),
                data: qr,
                width: 90,
                height: 90,
              ),
            ),
          ],
        ),
      ),
    );
    return document.save();
  }
}
