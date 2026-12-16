import 'dart:convert';
import '../../../shared/models/entities.dart';

String provisionalReceiptQrData(Sale sale, String businessName) => jsonEncode({
  'type': 'eazy_pos_offline_provisional_receipt',
  'reference': sale.invoiceNo,
  'seller': businessName,
  'issued_at': sale.createdAt.toUtc().toIso8601String(),
  'total': (sale.total / 100).toStringAsFixed(2),
  'tax': (sale.tax / 100).toStringAsFixed(2),
  'currency': 'SAR',
  'status': 'provisional_pending_sync',
});

/// Phase 1 fields for a simplified receipt, encoded as UTF-8 TLV.
String? phaseOneReceiptQrData(Sale sale, String seller, String vatNumber) {
  seller = seller.trim();
  vatNumber = vatNumber.trim();
  if (seller.isEmpty ||
      !RegExp(r'^3[0-9]{13}3$').hasMatch(vatNumber) ||
      sale.serverId != null ||
      sale.status != 'final' ||
      sale.customer.isBusiness ||
      sale.total < 0 ||
      sale.tax < 0 ||
      sale.tax > sale.total) {
    return null;
  }
  final fields = [
    seller,
    vatNumber,
    sale.createdAt.toUtc().toIso8601String(),
    (sale.total / 100).toStringAsFixed(2),
    (sale.tax / 100).toStringAsFixed(2),
  ].map(utf8.encode).toList();
  if (fields.any((field) => field.length > 255)) return null;
  return base64Encode([
    for (var index = 0; index < fields.length; index++) ...[
      index + 1,
      fields[index].length,
      ...fields[index],
    ],
  ]);
}
