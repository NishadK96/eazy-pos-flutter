import 'package:eazy_pos/shared/widgets/cash_tender_dialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('cash denominations accumulate and display change', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showCashChange(context, 3200),
              child: const Text('Open cash'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open cash'));
    await tester.pumpAndSettle();
    final done = find.widgetWithText(FilledButton, 'Done');
    for (final value in [5, 10, 20, 50, 100, 200, 500]) {
      expect(find.text('+$value'), findsOneWidget);
    }
    await tester.tap(find.text('+5'));
    await tester.pump();
    expect(find.bySemanticsLabel('27.00 Saudi riyals'), findsOneWidget);
    await tester.tap(find.text('+50'));
    await tester.pump();
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      '55.00',
    );
    expect(find.bySemanticsLabel('23.00 Saudi riyals'), findsOneWidget);
    await tester.tap(done);
    await tester.pumpAndSettle();
    expect(done, findsNothing);
  });
}
