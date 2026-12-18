import 'package:eazy_pos/core/utils/money.dart';
import 'package:eazy_pos/core/localization/app_localizations.dart';
import 'package:eazy_pos/features/kitchen/presentation/kitchen_pos_screen.dart';
import 'package:eazy_pos/features/settings/application/order_type_settings_controller.dart';
import 'package:eazy_pos/features/store/app_store.dart';
import 'package:eazy_pos/shared/models/entities.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _tea = Product(
  id: '1',
  name: 'Tea',
  sku: 'TEA',
  barcode: '123',
  categoryId: 'drinks',
  purchasePrice: 500,
  sellingPrice: 1000,
  stock: 10,
  minimumStock: 0,
  variationId: '2',
);

const _teaWithSize = Product(
  id: 'tea-with-size',
  name: 'Tea with size',
  sku: 'TEA-SIZE',
  barcode: '124',
  categoryId: 'drinks',
  purchasePrice: 500,
  sellingPrice: 1000,
  stock: 10,
  minimumStock: 0,
  variationId: 'tea-variation',
  modifierGroups: [
    ModifierGroup(
      id: 'size',
      name: 'Size',
      maxSelections: 1,
      options: [
        ModifierOption(
          variationId: 'large',
          name: 'Large',
          priceAdjustment: 200,
        ),
      ],
    ),
  ],
);

void main() {
  testWidgets('kitchen layout switches without clearing the order', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    tester.view.physicalSize = const Size(1280, 850);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final container = ProviderContainer();
    addTearDown(container.dispose);
    await container
        .read(orderTypeSettingsProvider.notifier)
        .setKitchenDefault('Delivery');
    container
        .read(appStoreProvider.notifier)
        .replaceCatalog(
          const [_tea],
          [const Category(id: 'drinks', name: 'Beverages', icon: 'drink')],
        );
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(home: Scaffold(body: KitchenPosScreen())),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<DropdownButton<String>>(
            find.byKey(const ValueKey('kitchen-order-type')),
          )
          .value,
      'Delivery',
    );
    final productCard = find.byKey(const ValueKey('kitchen-product-1'));
    final standardCard = tester.getSize(productCard);
    await tester.tap(find.byKey(const ValueKey('kitchen-card-size')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('kitchen-card-size-compact')));
    await tester.pumpAndSettle();
    expect(tester.getSize(productCard).height, lessThan(standardCard.height));
    expect(tester.getSize(productCard).width, lessThan(standardCard.width));
    expect(tester.widget<Text>(find.text('Tea')).style?.fontSize, lessThan(13));
    expect(
      (await SharedPreferences.getInstance()).getString(
        'kitchen_pos_product_card_size',
      ),
      'compact',
    );
    await tester.tap(productCard);
    await tester.pumpAndSettle();

    await tester.tap(find.text('Add note'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.widgetWithText(TextField, 'Preparation instructions for this item'),
      'No ice',
    );
    expect(tester.testTextInput.isVisible, isTrue);
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(tester.testTextInput.isVisible, isFalse);
    expect(find.text('Edit note'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('kitchen-layout-switcher')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Light layout'));
    await tester.pumpAndSettle();

    expect(find.text('Quick edit keypad'), findsOneWidget);
    expect(find.text('Edit note'), findsOneWidget);
    expect(find.text('No ice'), findsOneWidget);
    expect(find.text('1 items'), findsOneWidget);
    expect(
      (await SharedPreferences.getInstance()).getBool(
        'kitchen_pos_light_layout',
      ),
      isTrue,
    );

    await tester.tap(find.byKey(const ValueKey('kitchen-layout-switcher')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Classic layout'));
    await tester.pumpAndSettle();

    expect(find.text('Current Order'), findsOneWidget);
    expect(find.text('Edit note'), findsOneWidget);
    expect(find.text('No ice'), findsOneWidget);
    expect(find.text('1 items'), findsOneWidget);
    expect(
      tester
          .widget<RiyalAmount>(
            find.byKey(const ValueKey('kitchen-order-total')),
          )
          .minorUnits,
      1000,
    );
    await tester.tap(productCard);
    await tester.pumpAndSettle();
    expect(tester.testTextInput.isVisible, isFalse);
    expect(find.text('2 items'), findsOneWidget);
    expect(find.text('No ice'), findsOneWidget);
    expect(find.text('Add note'), findsOneWidget);

    await tester.tap(productCard);
    await tester.pumpAndSettle();
    expect(find.text('2 items'), findsOneWidget);
    expect(
      tester
          .widget<RiyalAmount>(
            find.byKey(const ValueKey('kitchen-order-total')),
          )
          .minorUnits,
      3000,
    );
    expect(
      (await SharedPreferences.getInstance()).getBool(
        'kitchen_pos_modern_layout',
      ),
      isFalse,
    );
    Future<void> toggleSeparateItems() async {
      await tester.tap(find.byKey(const ValueKey('kitchen-layout-switcher')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.ancestor(
          of: find.text('Add each tap as a separate item'),
          matching: find.byType(CheckedPopupMenuItem<Object>),
        ),
      );
      await tester.pumpAndSettle();
    }

    await toggleSeparateItems();
    await tester.tap(productCard);
    await tester.pumpAndSettle();
    await tester.tap(productCard);
    await tester.pumpAndSettle();
    expect(find.text('4 items'), findsOneWidget);

    await toggleSeparateItems();
    await tester.tap(productCard);
    await tester.pumpAndSettle();
    expect(find.text('4 items'), findsOneWidget);
    await (await SharedPreferences.getInstance()).setBool(
      'kitchen_pos_modern_layout',
      true,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('kitchen POS exposes searchable customer selection', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1168, 660);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final container = ProviderContainer();
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(
          supportedLocales: [Locale('en'), Locale('ar')],
          localizationsDelegates: [AppLocalizations.delegate],
          home: Scaffold(body: KitchenPosScreen()),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('kitchen-customer-selector')));
    await tester.pumpAndSettle();

    expect(find.text('Customers'), findsOneWidget);
    expect(find.text('Walk-in Customer'), findsWidgets);
    expect(find.text('Add customer'), findsOneWidget);
    expect(find.text('Search name, business, phone or email'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'adding the same configured product from the catalog creates separate lines',
    (tester) async {
      tester.view.physicalSize = const Size(1168, 660);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final container = ProviderContainer();
      addTearDown(container.dispose);
      container
          .read(appStoreProvider.notifier)
          .replaceCatalog(
            const [_teaWithSize],
            [const Category(id: 'drinks', name: 'Beverages', icon: 'drink')],
          );
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(
            supportedLocales: [Locale('en'), Locale('ar')],
            localizationsDelegates: [AppLocalizations.delegate],
            home: Scaffold(body: KitchenPosScreen()),
          ),
        ),
      );
      await tester.pumpAndSettle();

      Future<void> addLargeTea({bool withDetails = false}) async {
        await tester.tap(
          find.byKey(const ValueKey('kitchen-product-tea-with-size')),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.descendant(
            of: find.byType(Dialog),
            matching: find.text('Large'),
          ),
        );
        await tester.pumpAndSettle();
        if (withDetails) {
          final increase = find.descendant(
            of: find.byType(Dialog),
            matching: find.byTooltip('Increase quantity'),
          );
          await tester.ensureVisible(increase);
          await tester.tap(increase);
          final note = find.widgetWithText(TextFormField, 'Item note');
          await tester.ensureVisible(note);
          await tester.enterText(note, 'Serve hot');
          await tester.pumpAndSettle();
        }
        await tester.tap(find.text('Add to order'));
        await tester.pumpAndSettle();
      }

      await tester.showKeyboard(find.byType(TextField).first);
      expect(tester.testTextInput.isVisible, isTrue);
      await addLargeTea();
      expect(tester.testTextInput.isVisible, isFalse);
      await addLargeTea(withDetails: true);
      expect(tester.testTextInput.isVisible, isFalse);

      expect(find.text('2 items'), findsOneWidget);
      expect(find.text('Serve hot'), findsOneWidget);
      final edit = find
          .byWidgetPredicate(
            (w) =>
                w.key is ValueKey<String> &&
                (w.key as ValueKey<String>).value.startsWith(
                  'kitchen-cart-add-modifiers-',
                ),
          )
          .last;
      await tester.ensureVisible(edit);
      await tester.tap(edit);
      await tester.pumpAndSettle();
      final note = find.widgetWithText(TextFormField, 'Item note');
      expect(tester.widget<TextFormField>(note).initialValue, 'Serve hot');
      expect(
        find.descendant(of: find.byType(Dialog), matching: find.text('2')),
        findsOneWidget,
      );
      await tester.enterText(note, 'No sugar');
      await tester.tap(find.text('Update item'));
      await tester.pumpAndSettle();
      expect(find.text('No sugar'), findsOneWidget);
      expect(
        tester
            .widget<RiyalAmount>(
              find.byKey(const ValueKey('kitchen-order-total')),
            )
            .minorUnits,
        3600,
      );
      await tester.tap(find.byKey(const ValueKey('kitchen-layout-switcher')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Classic layout'));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('kitchen-product-tea-with-size')),
      );
      await tester.pumpAndSettle();
      final dialog = find.byType(Dialog);
      expect(tester.widget<Dialog>(dialog).backgroundColor, Colors.white);
      final plus = find.descendant(
        of: dialog,
        matching: find.byTooltip('Increase quantity'),
      );
      final minus = find.descendant(
        of: dialog,
        matching: find.byTooltip('Decrease quantity'),
      );
      await tester.ensureVisible(plus);
      for (final button in [plus, minus]) {
        expect(tester.getSize(button).shortestSide, greaterThanOrEqualTo(48));
        await tester.tap(button);
        await tester.pumpAndSettle();
        expect(
          find.descendant(
            of: dialog,
            matching: find.text(button == plus ? '2' : '1'),
          ),
          findsOneWidget,
        );
      }
      expect(tester.takeException(), isNull);
    },
    variant: const TargetPlatformVariant({TargetPlatform.android}),
  );

  for (final size in [
    const Size(320, 700),
    const Size(390, 760),
    const Size(960, 760),
    const Size(1168, 660),
    const Size(1280, 850),
  ]) {
    testWidgets('kitchen order draft stays usable at ${size.width}px', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final container = ProviderContainer();
      addTearDown(container.dispose);
      container
          .read(appStoreProvider.notifier)
          .replaceCatalog(
            const [_tea],
            [const Category(id: 'drinks', name: 'Beverages', icon: 'drink')],
          );
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(home: Scaffold(body: KitchenPosScreen())),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Kitchen POS'), findsOneWidget);
      expect(find.text('Online checkout'), findsOneWidget);
      expect(find.text('Tea'), findsOneWidget);
      expect(tester.takeException(), isNull);
      expect(find.byKey(const ValueKey('kitchen-table-card')), findsNothing);
      final orderType = find.byKey(const ValueKey('kitchen-order-type'));
      expect(
        tester.widget<DropdownButton<String>>(orderType).value,
        'Takeaway',
      );
      await tester.tap(orderType);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Dine in'));
      await tester.pumpAndSettle();
      expect(find.byTooltip('Add guest'), findsNothing);
      expect(find.text('No waiter'), findsNothing);
      if (size.width >= 1100) {
        final tableRect = tester.getRect(
          find.byKey(const ValueKey('kitchen-table-card')),
        );
        expect(tableRect.top, lessThan(180));
        expect(tableRect.right, lessThanOrEqualTo(size.width));
        expect(tableRect.height, greaterThanOrEqualTo(36));
        if (size.height < 720) {
          final keypadSeven = tester.getRect(
            find.byKey(const ValueKey('kitchen-keypad-7')),
          );
          expect(keypadSeven.height, greaterThanOrEqualTo(34));
          expect(keypadSeven.bottom, lessThanOrEqualTo(size.height));
        }
      } else {
        final tableRect = tester.getRect(
          find.byKey(const ValueKey('kitchen-table-card')),
        );
        expect(tableRect.left, greaterThanOrEqualTo(0));
        expect(tableRect.right, lessThanOrEqualTo(size.width));
        expect(tableRect.bottom, lessThanOrEqualTo(size.height));
        expect(
          find.byKey(const ValueKey('kitchen-category-panel')),
          findsOneWidget,
        );
        if (size.width < 600) {
          expect(
            find.byKey(const ValueKey('kitchen-add-quantity')),
            findsOneWidget,
          );
        } else {
          expect(find.text('x1'), findsOneWidget);
        }
      }

      await tester.tap(find.byKey(const ValueKey('kitchen-product-1')));
      await tester.pumpAndSettle();
      if (size.width < 1100) {
        expect(find.text('View order (1)'), findsOneWidget);
        await tester.tap(
          find.byKey(const ValueKey('kitchen-mobile-order-toggle')),
        );
        await tester.pumpAndSettle();
        expect(find.text('Current Order'), findsOneWidget);
      }
      expect(
        tester
            .widget<RiyalAmount>(
              find.byKey(const ValueKey('kitchen-order-total')),
            )
            .minorUnits,
        1000,
      );
      expect(find.text('Tap an item to start an order.'), findsNothing);
      expect(container.read(appStoreProvider).cart, isEmpty);

      await tester.ensureVisible(find.byKey(const ValueKey('send-to-kitchen')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('send-to-kitchen')));
      await tester.pump();
      expect(
        find.textContaining('Set up a kitchen printer route'),
        findsOneWidget,
      );
      expect(container.read(appStoreProvider).sales, isEmpty);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('mobile quantity can be set without crowding search', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      const ProviderScope(
        child: MaterialApp(home: Scaffold(body: KitchenPosScreen())),
      ),
    );
    await tester.tap(find.byKey(const ValueKey('kitchen-add-quantity')));
    await tester.pumpAndSettle();
    expect(find.text('Quantity per item tap'), findsOneWidget);
    await tester.enterText(find.widgetWithText(TextField, 'Quantity'), '3');
    await tester.tap(find.text('Set quantity'));
    await tester.pumpAndSettle();
    expect(find.text('x3'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('desktop keypad applies a decimal order discount', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1168, 660);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final container = ProviderContainer();
    addTearDown(container.dispose);
    container
        .read(appStoreProvider.notifier)
        .replaceCatalog(
          const [_tea],
          [const Category(id: 'drinks', name: 'Beverages', icon: 'drink')],
        );
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(home: Scaffold(body: KitchenPosScreen())),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('kitchen-product-1')));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(OutlinedButton, 'Disc'));
    await tester.tap(find.widgetWithText(OutlinedButton, '2'));
    await tester.tap(find.widgetWithText(OutlinedButton, '.'));
    await tester.tap(find.widgetWithText(OutlinedButton, '5'));
    await tester.tap(find.widgetWithText(FilledButton, 'Enter'));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<RiyalAmount>(
            find.byKey(const ValueKey('kitchen-order-total')),
          )
          .minorUnits,
      750,
    );
    await tester.tap(find.widgetWithText(OutlinedButton, 'Price'));
    await tester.tap(find.widgetWithText(OutlinedButton, '1'));
    await tester.tap(find.widgetWithText(OutlinedButton, '2'));
    await tester.tap(find.widgetWithText(OutlinedButton, '.'));
    await tester.tap(find.widgetWithText(OutlinedButton, '5'));
    await tester.tap(find.widgetWithText(OutlinedButton, '0'));
    await tester.tap(find.widgetWithText(FilledButton, 'Enter'));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<RiyalAmount>(
            find.byKey(const ValueKey('kitchen-order-total')),
          )
          .minorUnits,
      1000,
    );
    expect(find.text('Custom price'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'order line unit price can be edited',
    (tester) async {
      tester.view.physicalSize = const Size(1168, 660);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final container = ProviderContainer();
      addTearDown(container.dispose);
      container
          .read(appStoreProvider.notifier)
          .replaceCatalog(
            const [_tea],
            [const Category(id: 'drinks', name: 'Beverages', icon: 'drink')],
          );
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(home: Scaffold(body: KitchenPosScreen())),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('kitchen-product-1')));
      await tester.pumpAndSettle();
      final editPrice = find.byKey(const ValueKey('kitchen-edit-price-1'));
      final search = find.byType(TextField).first;
      await tester.showKeyboard(search);
      await tester.tap(editPrice);
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('kitchen-line-price-field')),
        '12.50',
      );
      await tester.tap(find.widgetWithText(FilledButton, 'Apply'));
      await tester.pumpAndSettle();
      expect(tester.testTextInput.isVisible, isFalse);
      expect(find.text('Custom price'), findsOneWidget);
      expect(
        tester
            .widget<RiyalAmount>(
              find.byKey(const ValueKey('kitchen-order-total')),
            )
            .minorUnits,
        1250,
      );
      await tester.showKeyboard(search);
      await tester.tap(editPrice);
      await tester.pumpAndSettle();
      expect(tester.testTextInput.isVisible, isTrue);
      await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
      await tester.pumpAndSettle();
      expect(tester.testTextInput.isVisible, isFalse);
      expect(tester.takeException(), isNull);
    },
    variant: const TargetPlatformVariant({TargetPlatform.android}),
  );
}
