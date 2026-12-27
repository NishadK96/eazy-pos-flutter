import 'package:eazy_pos/features/kitchen/presentation/usb_ticket_recovery.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  for (final uncertain in [false, true]) {
    testWidgets('USB reconnect requires explicit retry, uncertain=$uncertain', (
      tester,
    ) async {
      var attached = false;
      var checks = 0;
      var retries = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                final retry = await showDialog<bool>(
                  context: context,
                  builder: (_) => UsbTicketRecovery(
                    printer: 'Kitchen',
                    uncertain: uncertain,
                    message: '',
                    check: () async {
                      checks++;
                      return attached;
                    },
                  ),
                );
                if (retry == true) retries++;
              },
              child: const Text('Show'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Show'));
      await tester.pumpAndSettle();
      final button = find.widgetWithText(FilledButton, 'Retry kitchen ticket');
      expect(find.text('USB printer disconnected'), findsOneWidget);
      expect(tester.widget<FilledButton>(button).onPressed, isNull);
      attached = true;
      await tester.pump(const Duration(seconds: 1));
      await tester.pump();
      expect(find.text('USB printer detected'), findsOneWidget);
      expect(retries, 0);
      if (uncertain) {
        expect(tester.widget<FilledButton>(button).onPressed, isNull);
        await tester.tap(find.byType(Checkbox));
        await tester.pump();
      }
      final retry = tester.widget<FilledButton>(button).onPressed!;
      retry();
      retry();
      await tester.pumpAndSettle();
      expect(retries, 1);
      final previous = checks;
      await tester.pump(const Duration(seconds: 3));
      expect(checks, previous);
    });
  }
}
