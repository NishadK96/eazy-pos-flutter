import 'package:eazy_pos/features/cash_register/domain/cash_register_entities.dart';
import 'package:eazy_pos/features/cash_register/presentation/register_reports.dart';
import 'package:eazy_pos/features/printers/application/printer_document_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  for (final paper in ['58mm', '80mm', 'A4']) {
    testWidgets('register report with many payment methods on $paper', (
      tester,
    ) async {
      await tester.pumpWidget(const MaterialApp(home: Scaffold()));
      final context = tester.element(find.byType(Scaffold));
      final report = RegisterReport(
        location: 'فرع المطعم',
        note: 'Closing note\nنهاية الوردية',
        summary: CashRegisterSummary(
          registerId: '463',
          status: 'closed',
          expectedTotals: {
            for (var i = 0; i < 30; i++) 'Payment method $i': 10,
          },
          actualTotals: const {'Payment method 1': 9},
          variance: const {'Payment method 1': -1},
          expectedTotal: 300,
          actualTotal: 299,
        ),
      );
      final bytes = await tester.runAsync(
        () => report.buildPdf(
          context,
          roll: paper == 'A4' ? null : PrinterDocumentService.formatFor(paper),
        ),
      );
      expect(String.fromCharCodes(bytes!.take(5)), '%PDF-');
      expect(tester.takeException(), isNull);
    });
  }
}
