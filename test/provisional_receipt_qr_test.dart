import 'dart:convert';

import 'package:eazy_pos/features/offline_pos/domain/provisional_receipt_qr.dart';
import 'package:eazy_pos/shared/models/entities.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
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
