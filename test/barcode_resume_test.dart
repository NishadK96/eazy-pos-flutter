import 'dart:async';
import 'package:eazy_pos/features/pos/pos_screen.dart';
import 'package:eazy_pos/shared/models/entities.dart';
import 'package:eazy_pos/features/pos/barcode_resume.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('Escape cancels the scanned product dialog without saving', (tester) async {
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: Builder(
      builder: (context) => TextButton(
        onPressed: () => showDialog<Product>(
          context: context,
          barrierDismissible: false,
          builder: (_) => ScannedProductDialog(
            barcode: '00123',
            location: '7',
            units: const [LookupOption(id: '1', name: 'Piece')],
            taxes: const [],
            save: (_) => throw StateError('Unexpected save'),
          ),
        ),
        child: const Text('Scan'),
      ),
    ))));
    await tester.tap(find.text('Scan'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField).first, 'Tea');
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byType(ScannedProductDialog), findsNothing);
  });

  testWidgets('scanned product validates stock and submits the original barcode once', (tester) async {
    final pending = Completer<Product>();
    final drafts = <ProductDraft>[];
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: ScannedProductDialog(
      barcode: '00123',
      location: '7',
      units: const [LookupOption(id: '1', name: 'Piece')],
      taxes: const [LookupOption(id: '3', name: 'VAT', value: 15)],
      save: (draft) {
        drafts.add(draft);
        return pending.future;
      },
    ))));
    await tester.pumpAndSettle();
    final fields = find.byType(TextFormField);
    await tester.enterText(fields.at(0), 'Tea');
    await tester.enterText(fields.at(1), '11.50');
    final save = find.text('Save product');
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(drafts, isEmpty);
    await tester.enterText(fields.at(2), '5');
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(drafts, isEmpty);
    expect(find.text('Select a tax rate or No tax'), findsOneWidget);
    await tester.tap(find.text('VAT / Tax'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('VAT (15%)').last);
    await tester.pumpAndSettle();
    await tester.tap(save);
    await tester.tap(save);
    await tester.pump();
    expect(drafts.single.sku, '00123');
    expect(drafts.single.sellingPrice, 1000);
    expect(drafts.single.sellingPriceIncTax, 1150);
    expect(drafts.single.taxId, '3');
    expect(drafts.single.taxPercent, 15);
    expect(drafts.single.openingStock, 5);
    expect(drafts.single.locationIds, ['7']);
    await tester.pumpWidget(const SizedBox());
    pending.completeError(StateError('closed'));
    await tester.pump();
  });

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
