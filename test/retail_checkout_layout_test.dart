import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:eazy_pos/features/pos/retail_checkout_layout.dart';

void main() {
  for (final height in [230.0, 330.0, 390.0, 640.0]) {
    testWidgets('checkout actions reachable at height $height', (tester) async {
      var tapped = false;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 330,
              height: height,
              child: RetailCheckoutLayout(
                details: (compact) => SizedBox(height: compact ? 340 : 500),
                actions: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const SizedBox(height: 58, child: Text('Total Payable')),
                    FilledButton(
                      onPressed: () => tapped = true,
                      child: const Text('Pay Now'),
                    ),
                    const SizedBox(
                      height: 98,
                      child: Align(
                        alignment: Alignment.bottomCenter,
                        child: Text('Cash'),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      expect(tester.takeException(), isNull);
      expect(find.text('Cash').hitTestable(), findsOneWidget);
      await tester.tap(find.text('Pay Now'));
      expect(tapped, isTrue);
    });
  }
}
