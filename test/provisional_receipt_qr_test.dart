import 'dart:convert';
import 'package:flutter/services.dart';
import 'package:pdf/pdf.dart';
import 'package:eazy_pos/features/printers/application/printer_document_service.dart';
import 'package:eazy_pos/features/printers/domain/printer_settings.dart';

import 'package:eazy_pos/features/offline_pos/domain/provisional_receipt_qr.dart';
import 'package:eazy_pos/shared/models/entities.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final date = DateTime.utc(2026, 12, 16, 10);
  final sale = Sale(
    localId: 'offline-1',
    invoiceNo: 'OFF-1',
    createdAt: date,
    updatedAt: date,
    customer: const Customer(id: '1', name: 'Walk-in'),
    items: const [],
    paymentMethod: 'cash',
    total: 11500,
    tax: 1500,
    discount: 0,
    syncStatus: SyncStatus.pending,
  );

  test('offline billing fallback embeds a cached logo when available', () async {
    const settings = PrinterSettings(templates: {
      'billing-retail': PrinterTemplate.bilingualReceipt,
    });
    final data = await rootBundle.load('assets/branding/eazy_pos_icon.png');
    Future<int> imageCount(Uint8List? logo) async {
      final pdf = await PrinterDocumentService.receipt(
        sale, 'Test', settings, PdfPageFormat.a4, logo: logo,
      );
      return RegExp(r'/Subtype\s*/Image\b').allMatches(latin1.decode(pdf)).length;
    }
    final plain = await imageCount(null);
    expect(await imageCount(data.buffer.asUint8List()), greaterThan(plain));
    expect(await imageCount(Uint8List.fromList([1, 2, 3])), plain);
  });

  test('compacts the printed bill reference without dropping digits', () {
    const reference = 'OFF-K-1797526942082435';
    final compact = compactOfflineBillReference(reference);
    expect(compact.length, lessThan(reference.length));
    expect(int.parse(compact.substring(6), radix: 36), 1797526942082435);
    expect(compactOfflineBillReference('2026-0662'), '2026-0662');
  });

  test('phase one QR uses UTF-8 byte lengths and the five invoice fields', () {
    const seller = 'مؤسسة الاختبار';
    final bytes = base64Decode(
      phaseOneReceiptQrData(sale, seller, '300000000000003')!,
    );
    final fields = [
      seller,
      '300000000000003',
      '2026-12-16T10:00:00.000Z',
      '115.00',
      '15.00',
    ];
    var offset = 0;
    for (var i = 0; i < fields.length; i++) {
      expect(bytes[offset++], i + 1);
      final length = bytes[offset++];
      expect(length, utf8.encode(fields[i]).length);
      expect(utf8.decode(bytes.sublist(offset, offset + length)), fields[i]);
      offset += length;
    }
    expect(offset, bytes.length);
    expect(phaseOneReceiptQrData(sale, seller, 'invalid'), isNull);
    expect(
      phaseOneReceiptQrData(
        sale.copyWith(status: 'draft'),
        seller,
        '300000000000003',
      ),
      isNull,
    );
  });
}
