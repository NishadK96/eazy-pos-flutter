import 'package:eazy_pos/features/pos/barcode_resume.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('resume restores scanner and respects edits and payment', (
    tester,
  ) async {
    final barcode = FocusNode();
    final search = FocusNode();
    addTearDown(barcode.dispose);
    addTearDown(search.dispose);
    var allowed = true;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              BarcodeResume(
                focus: barcode,
                canResume: () => allowed,
                child: TextField(focusNode: barcode),
              ),
              TextField(focusNode: search),
            ],
          ),
        ),
      ),
    );
    Future<void> resume() async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump(const Duration(minutes: 30));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
    }

    await resume();
    expect(barcode.hasFocus, isTrue);
    search.requestFocus();
    await tester.pump();
    await resume();
    expect(search.hasFocus, isTrue);
    search.unfocus();
    allowed = false;
    await tester.pump();
    await resume();
    expect(barcode.hasFocus, isFalse);
    allowed = true;
    showDialog<void>(
      context: tester.element(find.byType(BarcodeResume)),
      builder: (_) => const AlertDialog(title: Text('Payment')),
    );
    await tester.pumpAndSettle();
    await resume();
    expect(barcode.hasFocus, isFalse);
  });
}
