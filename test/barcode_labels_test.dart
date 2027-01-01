import 'dart:convert';
import 'package:eazy_pos/features/printers/application/barcode_labels.dart';
import 'package:eazy_pos/features/printers/domain/printer_settings.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pdf/pdf.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final entry in barcodePaperSizes.entries) {
    test(
      'Label ${entry.key} uses its physical size and requested copies',
      () async {
        final format = barcodeFormat(entry.key);
        expect(format.width / PdfPageFormat.mm, closeTo(entry.value.$1, .01));
        expect(format.height / PdfPageFormat.mm, closeTo(entry.value.$2, .01));
        final bytes = await buildBarcodeLabels(
          settings: const PrinterSettings(),
          size: entry.key,
          name: 'قهوة',
          code: 'SKU-1000',
          price: 4900,
          store: 'Eazy POS',
          copies: 3,
          manufactured: DateTime(2026, 1, 1),
          expiry: DateTime(2027, 1, 1),
          batch: 'AB-123',
          showPrintDate: true,
        );
        final pdf = latin1.decode(bytes);
        expect(RegExp(r'/Type\s*/Page\b').allMatches(pdf).length, 3);
      },
    );
  }

  test('A4 sheets split copies across pages', () async {
    final bytes = await buildBarcodeLabels(
      settings: const PrinterSettings(barcodeColumns: 2),
      size: '50 × 25 mm',
      name: 'Coffee',
      code: '1234567890128',
      type: 'EAN13',
      price: 4900,
      store: 'Eazy POS',
      copies: 23,
      sheet: true,
    );
    expect(
      RegExp(r'/Type\s*/Page\b').allMatches(latin1.decode(bytes)).length,
      2,
    );
  });
}
