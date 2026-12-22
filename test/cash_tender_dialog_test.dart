import 'package:eazy_pos/shared/widgets/cash_tender_dialog.dart';
import 'package:eazy_pos/features/pos/open_drawer_button.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('drawer shortcut sends one pulse without a sale on double tap', (tester) async {
    const channel = MethodChannel('com.eazy.pos/bluetooth_printer');
    final messenger = tester.binding.defaultBinaryMessenger;
    final commands = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      commands.add(call.method);
      return true;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await tester.pumpWidget(const ProviderScope(child: MaterialApp(
      home: Scaffold(body: Row(children: [
        OpenDrawerButton(), OpenDrawerButton(expanded: true),
      ])),
    )));
    await tester.tap(find.byTooltip('Open Drawer'));
    await tester.tap(find.text('Open Drawer'));
    await tester.pumpAndSettle();
    expect(commands, ['hasSunmiPrinter', 'openSunmiDrawer']);
    expect(find.text('Drawer command sent.'), findsOneWidget);
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
  });

  testWidgets('cash denominations accumulate and display change', (
    tester,
  ) async {
    const channel = MethodChannel('com.eazy.pos/bluetooth_printer');
    final messenger = tester.binding.defaultBinaryMessenger;
    final commands = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'hasSunmiPrinter') return true;
      commands.add(call.method);
      return true;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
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
    await tester.tapAt(const Offset(4, 4));
    await tester.pumpAndSettle();
    expect(commands, isEmpty);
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
    expect(commands, ['openSunmiDrawer']);
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
  });
}
