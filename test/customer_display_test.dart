import 'package:eazy_pos/core/utils/money.dart';
import 'package:eazy_pos/features/pos/customer_display.dart';
import 'package:eazy_pos/features/pos/rear_customer_display.dart';
import 'package:eazy_pos/shared/models/entities.dart';
import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets(
    'customer display is opt-in and shows the saved order total',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const channel = MethodChannel('com.eazy.pos/customer_display');
      const printer = MethodChannel('com.eazy.pos/bluetooth_printer');
      final drawerCalls = <String>[];
      messenger.setMockMethodCallHandler(printer, (call) async {
        if (call.method == 'hasSunmiPrinter') return true;
        drawerCalls.add(call.method);
        if (drawerCalls.length > 1) throw PlatformException(code: 'offline');
        return true;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(printer, null));
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return switch (call.method) {
          'isShowing' || 'preview' => true,
          _ => null,
        };
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      await tester.binding.setSurfaceSize(const Size(320, 320));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      const product = Product(
        id: '1',
        variationId: '1',
        name: 'Coffee',
        sku: 'COFFEE',
        barcode: '',
        categoryId: '',
        purchasePrice: 0,
        sellingPrice: 1000,
        stock: 10,
        minimumStock: 0,
      );
      final now = DateTime.now();
      final sale = Sale(
        localId: '1',
        invoiceNo: '1',
        createdAt: now,
        updatedAt: now,
        customer: const Customer(id: '1', name: 'Private customer name'),
        items: List.filled(20, const CartLine(product: product, quantity: 1.5)),
        paymentMethod: 'cash',
        total: 29999,
        tax: 0,
        discount: 1,
        syncStatus: SyncStatus.synced,
      );
      final navigator = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: navigator,
          home: const Scaffold(
            body: SingleChildScrollView(child: CustomerDisplaySetting()),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await showCustomerDisplay(navigator.currentState!, sale);
      expect(find.text('Your order'), findsNothing);

      await showCustomerDisplay(
        navigator.currentState!,
        sale,
        offerCashChange: true,
      );
      expect(find.byType(AlertDialog), findsNothing);

      await tester.tap(find.widgetWithText(SwitchListTile, 'Customer display'));
      await tester.pumpAndSettle();
      final display = showCustomerDisplay(
        navigator.currentState!,
        sale,
        offerCashChange: true,
      );
      await tester.pumpAndSettle();
      expect(find.text('Your order'), findsOneWidget);
      expect(find.text('Coffee'), findsWidgets);
      expect(find.text('×1.5'), findsWidgets);
      expect(find.text(money(sale.total)), findsOneWidget);
      expect(find.text('Private customer name'), findsNothing);
      expect(drawerCalls, isEmpty);
      final drawer = find.text('Open Drawer');
      if (defaultTargetPlatform == TargetPlatform.android) {
        expect(drawer, findsOneWidget);
        await tester.tap(drawer);
        await tester.pump();
        await tester.tap(drawer);
        await tester.pump(const Duration(milliseconds: 350));
        expect(drawerCalls, ['openSunmiDrawer']);
        expect(find.text('Drawer command sent.'), findsOneWidget);
        await tester.pump(const Duration(seconds: 3));
        await tester.pumpAndSettle();
        await tester.tap(drawer);
        await tester.pumpAndSettle();
        expect(drawerCalls, ['openSunmiDrawer', 'openSunmiDrawer']);
        expect(find.textContaining('Unable to open drawer'), findsOneWidget);
        await tester.pump(const Duration(seconds: 3));
        await tester.pumpAndSettle();
      } else {
        expect(drawer, findsNothing);
      }
      await tester.drag(find.byType(ListView), const Offset(0, -260));
      await tester.pumpAndSettle();
      expect(find.text(money(sale.total)), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.tap(find.text('Calculate change'));
      await tester.pumpAndSettle();
      expect(find.text('+500'), findsOneWidget);
      await tester.tap(find.text('Done'));
      await tester.pumpAndSettle();
      if (defaultTargetPlatform == TargetPlatform.android) {
        expect(drawerCalls, List.filled(3, 'openSunmiDrawer'));
        await tester.pump(const Duration(seconds: 3));
        await tester.pumpAndSettle();
      } else {
        expect(drawerCalls, isEmpty);
      }
      await tester.tap(find.byIcon(Icons.close));
      await tester.pumpAndSettle();
      await display;
      expect(find.text('Customer display'), findsOneWidget);
      final previewButton = find.text('Preview rear display');
      await tester.ensureVisible(previewButton);
      await tester.tap(previewButton);
      await tester.pumpAndSettle();
      final preview = calls.singleWhere((call) => call.method == 'preview');
      expect(preview.arguments, {'arabic': false});

      final preferences = await SharedPreferences.getInstance();
      await preferences.setBool(rearCustomerDisplayKey, true);
      final rearDisplay = RearCustomerDisplay();
      rearDisplay.update(
        sale.items.take(1).toList(),
        sale.total,
        arabic: false,
      );
      tester.binding.scheduleFrame();
      await tester.pumpAndSettle();
      final snapshot = calls.singleWhere((call) => call.method == 'update');
      expect(snapshot.arguments['total'], money(sale.total));
      expect(snapshot.arguments['items'], [
        {'name': 'Coffee', 'quantity': '1.5'},
      ]);
      final bothEnabled = showCustomerDisplay(
        navigator.currentState!,
        sale,
        offerCashChange: true,
      );
      await tester.pumpAndSettle();
      if (defaultTargetPlatform == TargetPlatform.android) {
        expect(find.text('Your order'), findsOneWidget);
        expect(find.text('Calculate change'), findsOneWidget);
        await tester.tap(find.byIcon(Icons.close));
        await tester.pumpAndSettle();
      } else {
        expect(find.text('Your order'), findsNothing);
      }
      await bothEnabled;

      // A rear-only configuration must never interrupt the cashier.
      await tester.tap(find.widgetWithText(SwitchListTile, 'Customer display'));
      await tester.pumpAndSettle();
      final rearOnly = showCustomerDisplay(navigator.currentState!, sale);
      await tester.pumpAndSettle();
      expect(find.text('Your order'), findsNothing);
      await rearOnly;

      rearDisplay.complete(sale, arabic: false);
      rearDisplay.update(const [], 0, arabic: false);
      await tester.pumpAndSettle();
      expect(calls.last.arguments['total'], money(sale.total));
      expect(calls.last.arguments['items'], hasLength(20));

      rearDisplay.update(sale.items.take(1).toList(), 1500, arabic: false);
      await tester.pumpAndSettle();
      expect(calls.last.arguments['total'], money(1500));
      expect(calls.last.arguments['items'], hasLength(1));

      rearDisplay.update(const [], 0, arabic: false);
      await tester.pumpAndSettle();
      expect(calls.last.arguments['items'], isEmpty);

      rearDisplay.dispose();
      await tester.pumpAndSettle();
      expect(calls.last.method, 'clear');
    },
    variant: TargetPlatformVariant(<TargetPlatform>{
      TargetPlatform.android,
      TargetPlatform.windows,
    }),
  );
}
