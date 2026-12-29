import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:eazy_pos/app.dart';
import 'package:eazy_pos/apis/api.dart';
import 'package:eazy_pos/core/localization/app_localizations.dart';
import 'package:eazy_pos/core/theme/app_theme.dart';
import 'package:eazy_pos/features/auth/auth_controller.dart';
import 'package:eazy_pos/features/auth/account_menu.dart';
import 'package:eazy_pos/features/backend/presentation/backend_controller.dart';
import 'package:eazy_pos/features/cash_register/presentation/cash_register_controller.dart';
import 'package:eazy_pos/features/cash_register/domain/cash_register_entities.dart';
import 'package:eazy_pos/features/home/module_screens.dart';
import 'package:eazy_pos/features/pos/pos_screen.dart';
import 'package:eazy_pos/features/settings/application/pos_operating_mode_controller.dart';
import 'package:eazy_pos/features/printers/presentation/printer_settings_screen.dart';
import 'package:eazy_pos/features/printers/application/printer_controller.dart';
import 'package:eazy_pos/features/products/presentation/product_management_screens.dart';
import 'package:eazy_pos/features/purchases/presentation/purchase_screens.dart';
import 'package:eazy_pos/features/purchases/presentation/purchase_controller.dart';
import 'package:eazy_pos/features/purchases/domain/purchase_entities.dart';
import 'package:eazy_pos/features/reports/presentation/reports_screen.dart';
import 'package:eazy_pos/features/store/app_store.dart';
import 'package:eazy_pos/features/kitchen/presentation/restaurant_screen.dart';
import 'package:eazy_pos/shared/models/entities.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('login opens the application', (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          authControllerProvider.overrideWith(_SignedOutAuthController.new),
        ],
        child: const EazyPosApp(),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Start your shift'), findsOneWidget);
    expect(find.text('Continue to Eazy POS'), findsOneWidget);
  });

  testWidgets('login diagnostic identifies local secure storage failures', (
    tester,
  ) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          authControllerProvider.overrideWith(_DiagnosticAuthController.new),
        ],
        child: const EazyPosApp(),
      ),
    );
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).at(0), 'cashier');
    await tester.enterText(find.byType(TextField).at(1), 'password');
    await tester.ensureVisible(find.text('Continue to Eazy POS'));
    await tester.tap(find.text('Continue to Eazy POS'));
    await tester.pumpAndSettle();

    expect(
      find.textContaining('Unable to access secure data on this device.'),
      findsOneWidget,
    );
    expect(
      find.textContaining('Diagnostic code: DEVICE-IDENTITY-PLATFORM'),
      findsOneWidget,
    );
  });

  testWidgets('a restored native session skips the login screen', (
    tester,
  ) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          authControllerProvider.overrideWith(_SignedInAuthController.new),
          backendControllerProvider.overrideWith(_ReadyBackendController.new),
        ],
        child: const EazyPosApp(),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Start your shift'), findsNothing);
    expect(find.byType(DashboardScreen), findsOneWidget);
  });

  testWidgets('login remains compact without overflow at 320px', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          authControllerProvider.overrideWith(_SignedOutAuthController.new),
        ],
        child: const EazyPosApp(),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Continue to Eazy POS'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (final scale in [1.0, 1.25]) {
    testWidgets(
      'business mismatch can reset the saved device and retry login at $scale scale',
      (tester) async {
        // A Windows laptop at 125% scaling must keep recovery actions reachable.
        tester.view.physicalSize = const Size(1366, 768);
        tester.view.devicePixelRatio = scale;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final container = ProviderContainer(
          overrides: [
            authControllerProvider.overrideWith(
              _BusinessMismatchAuthController.new,
            ),
          ],
        );
        addTearDown(container.dispose);
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: const EazyPosApp(),
          ),
        );
        await tester.pumpAndSettle();

        await tester.enterText(find.byType(TextField).at(0), 'other-business');
        await tester.enterText(find.byType(TextField).at(1), 'password');
        await tester.ensureVisible(find.text('Continue to Eazy POS'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Continue to Eazy POS'));
        await tester.pumpAndSettle();

        expect(find.text('Remove saved accounts and sign in'), findsOneWidget);
        await tester.ensureVisible(
          find.text('Remove saved accounts and sign in'),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Remove saved accounts and sign in'));
        await tester.pumpAndSettle();
        expect(
          find.text('Use this device for another business?'),
          findsOneWidget,
        );

        await tester.tap(find.text('Remove accounts and continue'));
        await tester.pumpAndSettle();

        final controller =
            container.read(authControllerProvider.notifier)
                as _BusinessMismatchAuthController;
        expect(controller.deviceReset, isTrue);
        expect(controller.loginAttempts, 2);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('mobile account menu confirms and completes logout', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 760);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final container = ProviderContainer(
      overrides: [
        authControllerProvider.overrideWith(_SignedInAuthController.new),
        cashRegisterControllerProvider.overrideWith(_NoRegisterController.new),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const _AccountMenuTestApp(),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Account'));
    await tester.pumpAndSettle();

    expect(find.text('Switch user'), findsOneWidget);
    expect(find.text('Log out'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.tap(find.text('Log out'));
    await tester.pumpAndSettle();
    expect(find.text('Log out of Eazy POS?'), findsOneWidget);

    await tester.tap(find.text('Log out'));
    await tester.pumpAndSettle();
    expect(
      (container.read(authControllerProvider.notifier)
              as _SignedInAuthController)
          .loggedOut,
      isTrue,
    );
  });

  testWidgets('language switch changes the app to Arabic and RTL', (
    tester,
  ) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          authControllerProvider.overrideWith(_SignedOutAuthController.new),
        ],
        child: const EazyPosApp(),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('العربية'));
    await tester.pumpAndSettle();

    expect(find.text('ابدأ ورديتك'), findsOneWidget);
    expect(
      tester
          .widget<Directionality>(find.byType(Directionality).first)
          .textDirection,
      TextDirection.rtl,
    );
  });

  testWidgets('Retail search keeps the query by default and clears it when enabled', (tester) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final container = _keyboardCartContainer(withPurchaseAccess: true);
    addTearDown(container.dispose);
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: const _PosTestApp(),
    ));
    await tester.pumpAndSettle();
    final field = find.descendant(
      of: find.byType(RawAutocomplete<Product>),
      matching: find.byType(TextField),
    );
    final product = container.read(appStoreProvider).products.first;
    await tester.enterText(field, product.sku);
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Show purchase cost'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Cost '), findsOneWidget);
    expect(tester.widget<TextField>(field).controller!.text, product.sku);
    expect(container.read(appStoreProvider).cart.first.quantity, 1);
    await tester.tap(find.byTooltip('Hide purchase cost'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Cost '), findsNothing);
    Future<void> selectProduct() async {
      await tester.enterText(field, 'Keyboard');
      await tester.pump();
      final search = tester.widget<RawAutocomplete<Product>>(find.byType(RawAutocomplete<Product>));
      search.textEditingController!.text = product.name;
      search.onSelected!(product);
      await tester.pumpAndSettle();
    }
    await selectProduct();
    expect(tester.widget<TextField>(field).controller!.text, 'Keyboard');
    await tester.tap(find.byTooltip('Adjust layout').first);
    await tester.pumpAndSettle();
    await tester.tap(find.byType(CheckedPopupMenuItem<bool>));
    await tester.pumpAndSettle();
    expect((await SharedPreferences.getInstance()).getBool('retail.clear_search_after_add'), true);
    await selectProduct();
    expect(tester.widget<TextField>(field).controller!.text, isEmpty);
    expect(
      container.read(appStoreProvider).cart.singleWhere(
        (line) => line.product.id == product.id,
      ).quantity,
      3,
    );
    await tester.pump(const Duration(seconds: 9));
    await tester.pumpAndSettle();
  });

  testWidgets('F2 focuses the POS product search', (tester) async {
    await tester.pumpWidget(const ProviderScope(child: _PosTestApp()));
    await tester.pumpAndSettle();

    final search = tester.widget<TextField>(find.byType(TextField).first);
    expect(search.focusNode?.hasFocus, isFalse);

    await tester.sendKeyEvent(LogicalKeyboardKey.f2);
    await tester.pump();

    expect(search.focusNode?.hasFocus, isTrue);
  });

  testWidgets('quick add immediately resolves the next scan without a second lookup', (tester) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final backend = _QuickAddBackend();
    final container = ProviderContainer(overrides: [
      backendControllerProvider.overrideWith(() => backend),
      cashRegisterControllerProvider.overrideWith(_QuickAddRegister.new),
    ]);
    addTearDown(container.dispose);
    container.read(appStoreProvider.notifier).addUnit(const LookupOption(id: '1', name: 'Pieces'));
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container, child: const _PosTestApp(),
    ));
    await tester.pumpAndSettle();
    final barcode = find.widgetWithText(TextField, 'Barcode');
    Future<void> scan() async {
      await tester.enterText(barcode, '00123');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
    }
    await scan();
    final fields = find.byType(TextFormField);
    await tester.enterText(fields.at(0), 'Tea');
    await tester.enterText(fields.at(1), '4');
    await tester.enterText(fields.at(2), '5');
    expect(find.text('No tax rates available'), findsOneWidget);
    await tester.tap(find.text('VAT / Tax'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('No tax').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save product'));
    await tester.pumpAndSettle();
    await scan();
    expect(find.byType(ScannedProductDialog), findsNothing);
    expect(backend.lookups, 1);
    expect(container.read(appStoreProvider).cart.single.quantity, 2);
    container.read(appStoreProvider.notifier).upsertProduct(
      const Product(
        id: '9', name: 'Chips', sku: '6281036125705', barcode: '6281036125705',
        categoryId: '', purchasePrice: 0, sellingPrice: 500, stock: 5,
        minimumStock: 0, variationId: '12',
      ),
    );
    await tester.enterText(barcode, '281036125705');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(find.byType(ScannedProductDialog), findsNothing);
    expect(find.text('Incomplete barcode. Scan the product again.'), findsOneWidget);
    expect(container.read(appStoreProvider).cart.single.quantity, 2);
    container.read(appStoreProvider.notifier).upsertProduct(
      const Product(
        id: '10', name: 'Drink', sku: '0012000057397', barcode: '0012000057397',
        categoryId: '', purchasePrice: 0, sellingPrice: 200, stock: 5,
        minimumStock: 0, variationId: '13',
      ),
    );
    await tester.enterText(barcode, '012000057397');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(find.byType(ScannedProductDialog), findsNothing);
    expect(container.read(appStoreProvider).cart.last.product.id, '10');
    expect(backend.lookups, 2);
  });

  testWidgets('F2 works from the barcode field and keeps scanner input separate', (tester) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final container = _keyboardCartContainer();
    addTearDown(container.dispose);
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: const _PosTestApp(),
    ));
    await tester.pumpAndSettle();
    final barcode = find.widgetWithText(TextField, 'Barcode');
    await tester.tap(barcode);
    await tester.enterText(barcode, '123');
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.f2);
    await tester.pump();
    final search = tester.widget<RawAutocomplete<Product>>(find.byType(RawAutocomplete<Product>));
    expect(search.focusNode!.hasFocus, isTrue);
    expect(tester.widget<TextField>(barcode).controller!.text, '123');
    expect(container.read(appStoreProvider).cart.last.quantity, 1);
    await _controlShortcut(tester, LogicalKeyboardKey.keyB);
    final controller = tester.widget<TextField>(barcode).controller!;
    expect(tester.widget<TextField>(barcode).focusNode!.hasFocus, true);
    expect(controller.selection.textInside(controller.text), '123');
  });

  testWidgets('Retail shortcuts open saved orders, latest receipt and quotation', (tester) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final container = _keyboardCartContainer();
    addTearDown(container.dispose);
    final store = container.read(appStoreProvider.notifier);
    final cart = container.read(appStoreProvider).cart;
    Sale sale(int day) => Sale(
      localId: 'sale-$day', invoiceNo: 'INV-$day',
      createdAt: DateTime(2026, 12, day), updatedAt: DateTime(2026, 12, day),
      customer: const Customer(id: '1', name: 'Walk-in Customer'),
      items: cart, paymentMethod: 'cash', total: 2500, tax: 0, discount: 0,
      syncStatus: SyncStatus.synced,
    );
    store.replaceSales([sale(1), sale(2)]);
    store.holdCart();
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container, child: const _PosTestApp(),
    ));
    await tester.pumpAndSettle();
    await _controlShortcut(tester, LogicalKeyboardKey.keyO);
    expect(find.text('Recall'), findsOneWidget);
    expect(container.read(appStoreProvider).cart, isEmpty);
    await tester.tap(find.text('Recall'));
    await tester.pumpAndSettle();
    await _controlShortcut(tester, LogicalKeyboardKey.keyP);
    expect(find.widgetWithText(AlertDialog, 'INV-2'), findsOneWidget);
    expect(find.text('Print'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    await _controlShortcut(tester, LogicalKeyboardKey.keyQ);
    expect(find.text('Save quotation'), findsWidgets);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(container.read(appStoreProvider).cart, hasLength(2));
    await tester.tap(find.byTooltip('Adjust layout').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Keyboard shortcuts'));
    await tester.pumpAndSettle();
    expect(find.text('Ctrl+D'), findsOneWidget);
    expect(find.text('Ctrl+P'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.text('Keyboard shortcuts'), findsNothing);
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'POS keyboard controller');
    const channel = MethodChannel('com.eazy.pos/bluetooth_printer');
    final messenger = tester.binding.defaultBinaryMessenger;
    final commands = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      commands.add(call.method);
      return true;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await _controlShortcut(tester, LogicalKeyboardKey.keyD);
    expect(commands, ['hasSunmiPrinter', 'openSunmiDrawer']);
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
    expect(container.read(appStoreProvider).cart, hasLength(2));
  });

  testWidgets('F3 opens Item Search without leaving the POS', (tester) async {
    await tester.pumpWidget(const ProviderScope(child: _PosTestApp()));
    await tester.pumpAndSettle();

    await tester.sendKeyEvent(LogicalKeyboardKey.f3);
    await tester.pumpAndSettle();

    expect(find.text('Select product'), findsOneWidget);
    expect(find.byType(PosScreen), findsOneWidget);
  });

  testWidgets('F4 opens customer selector without leaving the POS', (
    tester,
  ) async {
    await tester.pumpWidget(const ProviderScope(child: _PosTestApp()));
    await tester.pumpAndSettle();

    await tester.sendKeyEvent(LogicalKeyboardKey.f4);
    await tester.pumpAndSettle();

    expect(find.text('Select customer'), findsOneWidget);
    expect(find.text('Walk-in Customer'), findsWidgets);
    expect(find.text('Add customer'), findsOneWidget);
    expect(find.byType(PosScreen), findsOneWidget);
  });

  testWidgets('F5 confirms clear cart and Escape cancels it', (tester) async {
    final container = _keyboardCartContainer();
    addTearDown(container.dispose);
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: const _PosTestApp(),
    ));
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.f5);
    await tester.pumpAndSettle();
    expect(find.text('Clear cart?'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(container.read(appStoreProvider).cart, hasLength(2));
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.digit5);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Clear Cart'));
    await tester.pumpAndSettle();
    expect(container.read(appStoreProvider).cart, isEmpty);
    await tester.sendKeyEvent(LogicalKeyboardKey.f5);
    await tester.pumpAndSettle();
    expect(find.text('Clear cart?'), findsNothing);
  });

  testWidgets('F6 holds the current retail sale', (tester) async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    const product = Product(
      id: 'price-shortcut-product',
      name: 'Shortcut product',
      sku: 'SHORTCUT-1',
      barcode: 'SHORTCUT-1',
      categoryId: 'test',
      purchasePrice: 500,
      sellingPrice: 1000,
      stock: 5,
      minimumStock: 0,
      variationId: 'price-shortcut-variation',
    );
    container.read(appStoreProvider.notifier).addToCart(product);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const _PosTestApp(),
      ),
    );
    await tester.pumpAndSettle();

    await tester.sendKeyEvent(LogicalKeyboardKey.f6);
    await tester.pumpAndSettle();

    expect(container.read(appStoreProvider).cart, isEmpty);
    expect(container.read(appStoreProvider).heldCarts, hasLength(1));
  });

  testWidgets('F8 opens gross discount editor for the current cart', (
    tester,
  ) async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    const product = Product(
      id: 'discount-shortcut-product',
      name: 'Discount shortcut product',
      sku: 'DISCOUNT-1',
      barcode: 'DISCOUNT-1',
      categoryId: 'test',
      purchasePrice: 500,
      sellingPrice: 1000,
      stock: 5,
      minimumStock: 0,
      variationId: 'discount-shortcut-variation',
    );
    container.read(appStoreProvider.notifier).addToCart(product);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const _PosTestApp(),
      ),
    );
    await tester.pumpAndSettle();

    await tester.sendKeyEvent(LogicalKeyboardKey.f8);
    await tester.pumpAndSettle();

    expect(find.text('Gross discount'), findsOneWidget);
    expect(find.text('Amount'), findsOneWidget);
    expect(find.text('Rate'), findsOneWidget);
  });

  testWidgets('cart keyboard entry changes the selected item quantity', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final container = _keyboardCartContainer();
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const _PosTestApp(),
      ),
    );
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.digit3);
    await tester.pump();
    expect(find.text('3_'), findsOneWidget);

    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(
      container
          .read(appStoreProvider)
          .cart
          .firstWhere((line) => line.product.id == 'keyboard-second')
          .quantity,
      3,
    );

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.sendKeyEvent(LogicalKeyboardKey.equal);
    await tester.pumpAndSettle();
    expect(
      container
          .read(appStoreProvider)
          .cart
          .firstWhere((line) => line.product.id == 'keyboard-first')
          .quantity,
      2,
    );
  });

  testWidgets('Enter opens keyboard actions for the selected cart item', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final container = _keyboardCartContainer();
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const _PosTestApp(),
      ),
    );
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();

    expect(find.text('Keyboard second product'), findsWidgets);
    expect(find.text('Edit unit price'), findsOneWidget);
    expect(find.text('Line discount'), findsOneWidget);
    expect(find.text('Remove item'), findsOneWidget);
  });

  testWidgets('Down after the last cart item selects Pay and Enter opens it', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final container = _keyboardCartContainer();
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const _PosTestApp(),
      ),
    );
    await tester.pumpAndSettle();

    await tester.sendKeyEvent(LogicalKeyboardKey.f2);
    await tester.pump();
    final search = tester.widget<TextField>(find.descendant(
      of: find.byType(RawAutocomplete<Product>),
      matching: find.byType(TextField),
    ));
    expect(search.focusNode?.hasFocus, isTrue);

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();

    expect(find.text('ENTER'), findsOneWidget);
    final payTarget = tester.widget<Semantics>(
      find.byKey(const ValueKey('pos-pay-keyboard-target')).first,
    );
    expect(payTarget.properties.selected, isTrue);

    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(find.text('Select payment method'), findsOneWidget);
  });

  testWidgets('payment keyboard requires two deliberate Enter presses', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final container = _keyboardCartContainer();
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const _PosTestApp(),
      ),
    );
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.f9);
    await tester.pumpAndSettle();

    expect(find.text('Select payment method'), findsOneWidget);
    expect(find.textContaining('use arrow keys'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(find.text('Press Enter again to confirm'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    expect(find.text('Press Enter again to confirm'), findsNothing);
  });

  testWidgets('POS customer selector opens quick customer creation', (
    tester,
  ) async {
    await tester.pumpWidget(const ProviderScope(child: _PosTestApp()));
    await tester.pumpAndSettle();

    await tester.sendKeyEvent(LogicalKeyboardKey.f4);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Add customer'));
    await tester.pumpAndSettle();

    expect(find.text('Customer name'), findsOneWidget);
    expect(find.text('Mobile number'), findsOneWidget);
    expect(find.text('Email (optional)'), findsOneWidget);
    expect(find.text('Create'), findsOneWidget);
  });

  testWidgets('credit sale requires a selected non-walk-in customer', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(2048, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    final container = _creditSaleContainer();
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const _PosTestApp(),
      ),
    );
    await tester.pumpAndSettle();

    await tester.sendKeyEvent(LogicalKeyboardKey.f12);
    await tester.pumpAndSettle();

    expect(find.text('Select a customer first'), findsOneWidget);
    expect(find.text('Select customer'), findsOneWidget);
    expect(
      find.textContaining('Credit cannot be assigned to the Walk-in Customer'),
      findsOneWidget,
    );
  });

  testWidgets('credit sale confirmation explains due amount and terms', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(2048, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    final container = _creditSaleContainer(selectCreditCustomer: true);
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const _PosTestApp(),
      ),
    );
    await tester.pumpAndSettle();

    await tester.sendKeyEvent(LogicalKeyboardKey.f12);
    await tester.pumpAndSettle();

    expect(find.text('Confirm credit sale'), findsOneWidget);
    expect(find.text('Riyadh Retail'), findsWidgets);
    expect(find.text('30 days'), findsOneWidget);
    expect(find.text('Create credit sale'), findsOneWidget);
    expect(find.textContaining('full invoice amount'), findsOneWidget);
  });

  testWidgets('mobile POS hides desktop shortcut labels', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    await tester.pumpWidget(const ProviderScope(child: _PosTestApp()));
    await tester.pumpAndSettle();

    expect(find.text('F2 / ⌃2'), findsNothing);
    expect(find.text('F4 / ⌃4'), findsNothing);
    expect(find.byType(PosScreen), findsOneWidget);
  });

  testWidgets('Products page renders its responsive management layout', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    await tester.pumpWidget(const ProviderScope(child: _ProductsTestApp()));
    await tester.pumpAndSettle();

    expect(find.text('Total Products'), findsOneWidget);
    expect(find.text('Low Stock'), findsOneWidget);
    expect(find.text('Out of Stock'), findsOneWidget);
    expect(find.text('Total Stock Value'), findsOneWidget);
    expect(find.text('No products match these filters'), findsOneWidget);
  });

  testWidgets('Create product uses a compact mobile header and action bar', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      const ProviderScope(
        child: MaterialApp(
          localizationsDelegates: [AppLocalizations.delegate],
          supportedLocales: [Locale('en'), Locale('ar')],
          home: ProductFormScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Create product'), findsOneWidget);
    expect(find.text('Products  /  Create product'), findsNothing);
    expect(find.text('Product name (English)'), findsOneWidget);
    expect(find.text('Product name (Arabic)'), findsOneWidget);
    expect(find.text('Save product'), findsOneWidget);
    expect(find.byIcon(Icons.more_horiz_rounded), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Quick add keeps essential fields on one page', (tester) async {
    tester.view.physicalSize = const Size(1200, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      const ProviderScope(
        child: MaterialApp(
          localizationsDelegates: [AppLocalizations.delegate],
          supportedLocales: [Locale('en'), Locale('ar')],
          home: ProductFormScreen(quick: true),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Product name'), findsOneWidget);
    expect(find.text('Barcode / SKU'), findsOneWidget);
    expect(find.text('Opening quantity'), findsOneWidget);
    expect(find.text('Advanced options'), findsNothing);
    await tester.tap(find.byType(Switch).first);
    await tester.pumpAndSettle();
    expect(find.text('Advanced options'), findsOneWidget);
    expect(find.text('Applicable tax'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Quick add exposes save and add another on mobile', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      const ProviderScope(
        child: MaterialApp(
          localizationsDelegates: [AppLocalizations.delegate],
          supportedLocales: [Locale('en'), Locale('ar')],
          home: ProductFormScreen(quick: true),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Save + new'), findsOneWidget);
    expect(find.text('Save'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('mobile POS keeps cart visible and opens it after adding', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    final container = _keyboardCartContainer();
    addTearDown(container.dispose);
    container.read(appStoreProvider.notifier).clearCart();

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const _PosTestApp(),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Cart empty'), findsOneWidget);
    expect(find.byKey(const ValueKey('mobile-cart-bar')), findsOneWidget);

    await tester.tap(find.text('Keyboard first product'));
    await tester.pumpAndSettle();
    expect(find.text('1 Item'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('mobile-cart-bar')));
    await tester.pumpAndSettle();
    expect(find.text('Current Order'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Create purchase order uses a compact mobile form', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    await tester.pumpWidget(
      const ProviderScope(
        child: MaterialApp(
          localizationsDelegates: [AppLocalizations.delegate],
          supportedLocales: [Locale('en'), Locale('ar')],
          home: PurchaseDocumentForm(
            type: PurchaseDocumentType.order,
            workspace: PurchaseWorkspaceState(),
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('Create Purchase Order'), findsOneWidget);
    expect(find.text('Purchases  /  Purchase Orders'), findsNothing);
    expect(find.text('Save draft'), findsOneWidget);
    expect(find.text('Create order'), findsOneWidget);
    expect(find.text('Order Details'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Dashboard renders its responsive business overview', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    await tester.pumpWidget(const ProviderScope(child: _DashboardTestApp()));
    await tester.pumpAndSettle();

    expect(find.text('Recent sales'), findsOneWidget);
    expect(find.text('Low stock'), findsWidgets);
    await tester.scrollUntilVisible(
      find.text('Sales overview'),
      500,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('Sales overview'), findsOneWidget);
    expect(find.text('Top selling products'), findsOneWidget);
    expect(find.text('Payment methods'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Sales history renders its responsive transaction workspace', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    await tester.pumpWidget(const ProviderScope(child: _SalesTestApp()));
    await tester.pumpAndSettle();

    expect(find.text('Sales history'), findsOneWidget);
    expect(find.text('Total sales'), findsOneWidget);
    expect(find.text('Total invoices'), findsOneWidget);
    expect(find.text('Total customers'), findsOneWidget);
    expect(find.text('Average order value'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('Recent sales'),
      250,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('Recent sales'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('Low stock'),
      350,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('Low stock'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Sales history explains credit payment and outstanding amount', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1440, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    final container = _creditSaleContainer(selectCreditCustomer: true);
    addTearDown(container.dispose);
    container
        .read(appStoreProvider.notifier)
        .checkout('due', serverId: '16', invoiceNo: '0016');

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const _SalesTestApp(),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.text('Payment due'), findsOneWidget);
    expect(find.text('Payment / sync'), findsOneWidget);
    await tester.tap(find.text('0016'));
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.text('Credit sale'), findsOneWidget);
    expect(find.textContaining('Outstanding:'), findsOneWidget);
    expect(find.text('Riyadh Retail'), findsWidgets);
    expect(find.text('Download PDF'), findsOneWidget);
    expect(find.text('Share PDF'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Sales details PDF actions fit on mobile', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final container = _creditSaleContainer(selectCreditCustomer: true);
    addTearDown(container.dispose);
    container
        .read(appStoreProvider.notifier)
        .checkout('due', serverId: '16', invoiceNo: '0016');

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const _SalesTestApp(),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('0016'));
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.text('Download PDF'), findsOneWidget);
    expect(find.text('Share PDF'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Sales mobile filters open as a responsive bottom sheet', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    await tester.pumpWidget(const ProviderScope(child: _SalesTestApp()));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Filters'));
    await tester.pumpAndSettle();

    expect(find.text('Date range'), findsOneWidget);
    expect(find.text('All customers'), findsOneWidget);
    expect(find.text('Payment method'), findsOneWidget);
    expect(find.text('Apply filters'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Reports render mobile filters and actions without overflow', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          authControllerProvider.overrideWith(_SignedOutAuthController.new),
        ],
        child: const _ReportsTestApp(),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Reports'), findsOneWidget);
    expect(find.text('Print'), findsOneWidget);
    expect(find.text('Export'), findsOneWidget);
    expect(find.text('All locations'), findsOneWidget);
    expect(find.textContaining('From:'), findsOneWidget);
    expect(find.textContaining('To:'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('core management screens render at phone width', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    for (final screen in const <Widget>[
      CategoriesScreen(),
      InventoryScreen(),
      CustomersScreen(),
      SyncScreen(),
      TaxSettingsScreen(),
      RestaurantScreen(),
    ]) {
      await tester.pumpWidget(_MobileScreenTestApp(child: screen));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('tax settings tile navigates', (tester) async {
    final router = GoRouter(
      initialLocation: '/settings',
      routes: [
        GoRoute(
          path: '/settings',
          builder: (_, _) => const Scaffold(body: SettingsScreen()),
        ),
        GoRoute(
          path: '/settings/taxes',
          builder: (_, _) => const Scaffold(body: TaxSettingsScreen()),
        ),
      ],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          authControllerProvider.overrideWith(_SignedOutAuthController.new),
        ],
        child: MaterialApp.router(
          routerConfig: router,
          theme: buildTheme(compact: true),
          localizationsDelegates: const [AppLocalizations.delegate],
          supportedLocales: const [Locale('en'), Locale('ar')],
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('Tax settings'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(find.text('Tax settings'));
    await tester.pumpAndSettle();
    expect(find.text('Open POS'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('connected workspaces fail safely at phone width', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    for (final screen in const <Widget>[
      PurchasesScreen(),
      PrinterSettingsScreen(),
    ]) {
      await tester.pumpWidget(_MobileScreenTestApp(child: screen));
      await tester.pump(const Duration(milliseconds: 100));
      expect(tester.takeException(), isNull);
    }
  });
}

class _SignedOutAuthController extends AuthController {
  @override
  Future<String?> build() async => null;
}

class _DiagnosticAuthController extends AuthController {
  @override
  Future<String?> build() async => null;

  @override
  Future<LoginResult> login(
    String username,
    String password, {
    required bool remember,
  }) async {
    state = const AsyncData(null);
    return const LoginResult.failure(
      LoginFailure.network,
      diagnosticCode: 'DEVICE-IDENTITY-PLATFORM',
    );
  }
}

class _BusinessMismatchAuthController extends AuthController {
  int loginAttempts = 0;
  bool deviceReset = false;

  @override
  Future<String?> build() async => null;

  @override
  Future<LoginResult> login(
    String username,
    String password, {
    required bool remember,
  }) async {
    loginAttempts += 1;
    state = const AsyncData(null);
    return const LoginResult.failure(
      LoginFailure.server,
      message:
          'Saved accounts on this device must belong to the same business.',
    );
  }

  @override
  Future<void> resetSavedDevice() async {
    deviceReset = true;
    state = const AsyncData(null);
  }
}

class _SignedInAuthController extends AuthController {
  bool loggedOut = false;

  @override
  Future<String?> build() async => 'test-token';

  @override
  Future<void> logout() async {
    loggedOut = true;
    state = const AsyncData(null);
  }
}

class _ReadyBackendController extends BackendController {
  @override
  Future<void> build() async {}
}

class _RetailSearchBackend extends _ReadyBackendController {
  @override
  Future<List<Product>> lookupProducts(String query, {bool skuOnly = false}) async => [];
}

class _QuickAddRegister extends CashRegisterController {
  @override
  Future<CashRegister?> build() async => CashRegister(
    id: '1', locationId: '1', status: 'open', createdAt: DateTime(2026),
    transactions: const [],
  );
}

class _QuickAddBackend extends _ReadyBackendController {
  int lookups = 0;
  @override
  Future<List<Product>> lookupProducts(String query, {bool skuOnly = false}) async {
    lookups++;
    return [];
  }

  @override
  Future<Product> createProduct(ProductDraft draft, {
    bool quick = false, bool reloadCatalog = true,
  }) async => const Product(
    id: '8', name: 'Tea', sku: '', barcode: '', categoryId: '',
    purchasePrice: 0, sellingPrice: 400, stock: 5, minimumStock: 0, variationId: '11',
  );
}

class _NoRegisterController extends CashRegisterController {
  @override
  Future<Never?> build() async => null;
}

class _AccountMenuTestApp extends StatelessWidget {
  const _AccountMenuTestApp();

  @override
  Widget build(BuildContext context) => MaterialApp(
    theme: buildTheme(compact: true),
    localizationsDelegates: const [AppLocalizations.delegate],
    supportedLocales: const [Locale('en'), Locale('ar')],
    home: Scaffold(
      body: Consumer(
        builder: (context, ref, _) => Center(
          child: FilledButton(
            onPressed: () => showAccountMenu(context, ref),
            child: const Text('Account'),
          ),
        ),
      ),
    ),
  );
}

ProviderContainer _creditSaleContainer({bool selectCreditCustomer = false}) {
  final container = ProviderContainer();
  const product = Product(
    id: 'credit-product',
    name: 'Credit product',
    sku: 'CREDIT-1',
    barcode: 'CREDIT-1',
    categoryId: 'test',
    purchasePrice: 500,
    sellingPrice: 1000,
    stock: 5,
    minimumStock: 0,
    variationId: 'credit-variation',
  );
  const walkIn = Customer(id: '1', name: 'Walk-in Customer');
  const creditCustomer = Customer(
    id: '15',
    name: 'Riyadh Retail',
    payTermNumber: '30',
    payTermType: 'days',
  );
  final store = container.read(appStoreProvider.notifier);
  store.restoreOfflineCatalog(
    products: const [product],
    categories: const [],
    customers: const [walkIn, creditCustomer],
    locations: const [BusinessLocation(id: '1', name: 'Main Store')],
    paymentOptions: const [PaymentOption(code: 'cash', label: 'Cash')],
    taxes: const [],
  );
  store.addToCart(product);
  if (selectCreditCustomer) store.selectCustomer(creditCustomer);
  return container;
}

ProviderContainer _keyboardCartContainer({bool withPurchaseAccess = false}) {
  final container = ProviderContainer(overrides: [
    if (withPurchaseAccess)
      backendControllerProvider.overrideWith(_RetailSearchBackend.new),
    if (withPurchaseAccess)
      posRoleAccessProvider.overrideWith((ref) => const PosRoleAccess(
        ConnectorAccess(isAdmin: false, permissions: {'purchase.view'}),
      )),
  ]);
  const first = Product(
    id: 'keyboard-first',
    name: 'Keyboard first product',
    sku: 'KEY-1',
    barcode: 'KEY-1',
    categoryId: 'test',
    purchasePrice: 500,
    sellingPrice: 1000,
    stock: 10,
    minimumStock: 0,
    variationId: 'keyboard-first-variation',
  );
  const second = Product(
    id: 'keyboard-second',
    name: 'Keyboard second product',
    sku: 'KEY-2',
    barcode: 'KEY-2',
    categoryId: 'test',
    purchasePrice: 700,
    sellingPrice: 1500,
    stock: 10,
    minimumStock: 0,
    variationId: 'keyboard-second-variation',
  );
  final store = container.read(appStoreProvider.notifier);
  store.restoreOfflineCatalog(
    products: const [first, second],
    categories: const [],
    customers: const [Customer(id: '1', name: 'Walk-in Customer')],
    locations: const [BusinessLocation(id: '1', name: 'Main Store')],
    paymentOptions: const [
      PaymentOption(code: 'cash', label: 'Cash'),
      PaymentOption(code: 'card', label: 'Card'),
    ],
    taxes: const [],
  );
  store.addToCart(first);
  store.addToCart(second);
  return container;
}

Future<void> _controlShortcut(WidgetTester tester, LogicalKeyboardKey key) async {
  await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
  await tester.sendKeyEvent(key);
  await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
  await tester.pumpAndSettle();
}

class _TestPrinterController extends PrinterController {
  @override
  Future<void> load() async {}
}

class _PosTestApp extends StatefulWidget {
  const _PosTestApp();

  @override
  State<_PosTestApp> createState() => _PosTestAppState();
}

class _PosTestAppState extends State<_PosTestApp> {
  late final GoRouter router = GoRouter(
    initialLocation: '/pos',
    routes: [
      GoRoute(
        path: '/pos',
        builder: (_, __) => ProviderScope(
          overrides: [printerControllerProvider.overrideWith(_TestPrinterController.new)],
          child: const Scaffold(body: PosScreen()),
        ),
      ),
    ],
  );

  @override
  void dispose() {
    router.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => MaterialApp.router(
    localizationsDelegates: const [AppLocalizations.delegate],
    supportedLocales: const [Locale('en'), Locale('ar')],
    routerConfig: router,
  );
}

class _ProductsTestApp extends StatelessWidget {
  const _ProductsTestApp();

  @override
  Widget build(BuildContext context) => const MaterialApp(
    localizationsDelegates: [AppLocalizations.delegate],
    supportedLocales: [Locale('en'), Locale('ar')],
    home: Scaffold(body: ProductsScreen()),
  );
}

class _DashboardTestApp extends StatelessWidget {
  const _DashboardTestApp();

  @override
  Widget build(BuildContext context) => const MaterialApp(
    localizationsDelegates: [AppLocalizations.delegate],
    supportedLocales: [Locale('en'), Locale('ar')],
    home: Scaffold(body: DashboardScreen()),
  );
}

class _SalesTestApp extends StatelessWidget {
  const _SalesTestApp();

  @override
  Widget build(BuildContext context) => const MaterialApp(
    localizationsDelegates: [AppLocalizations.delegate],
    supportedLocales: [Locale('en'), Locale('ar')],
    home: Scaffold(body: SalesScreen()),
  );
}

class _ReportsTestApp extends StatelessWidget {
  const _ReportsTestApp();

  @override
  Widget build(BuildContext context) => const MaterialApp(
    localizationsDelegates: [AppLocalizations.delegate],
    supportedLocales: [Locale('en'), Locale('ar')],
    home: Scaffold(body: ReportsScreen()),
  );
}

class _MobileScreenTestApp extends StatelessWidget {
  const _MobileScreenTestApp({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => ProviderScope(
    overrides: [
      authControllerProvider.overrideWith(_SignedOutAuthController.new),
    ],
    child: MaterialApp(
      theme: buildTheme(compact: true),
      localizationsDelegates: const [AppLocalizations.delegate],
      supportedLocales: const [Locale('en'), Locale('ar')],
      home: Scaffold(body: child),
    ),
  );
}
