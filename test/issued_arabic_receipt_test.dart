import 'dart:convert';
import 'dart:io';

import 'package:eazy_pos/features/invoice_layouts/application/issued_arabic_receipt.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final handoff = Platform.environment['CONNECTOR_RECEIPT_FIXTURE'];
  test(
    'renders the backend 80 mm handoff snapshot',
    () async {
      final response = jsonDecode(await File(handoff!).readAsString()) as Map;
      final receipt = response['data']['receipt'] as Map<String, dynamic>;
      final layoutId = receipt['layout']['layout']['id'].toString();
      expect(IssuedArabicReceipt.supports(receipt, layoutId), isTrue);
      expect(
        IssuedArabicReceipt.supports({
          ...receipt,
          'state': 'pending',
        }, layoutId),
        isFalse,
      );
      final bytes = await IssuedArabicReceipt.pdf(receipt);
      expect(ascii.decode(bytes.take(5).toList()), '%PDF-');
    },
    skip: handoff == null
        ? 'Set CONNECTOR_RECEIPT_FIXTURE to the handoff JSON.'
        : false,
  );
}
