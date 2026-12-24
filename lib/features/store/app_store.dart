import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../shared/models/entities.dart';

final appStoreProvider = NotifierProvider<AppStore, AppState>(AppStore.new);

class AppState {
  const AppState({
    required this.products,
    required this.categories,
    required this.customers,
    required this.sales,
    required this.purchases,
    required this.inventoryTransactions,
    required this.syncQueue,
    required this.locations,
    required this.paymentOptions,
    required this.stockItems,
    required this.units,
    required this.taxes,
    required this.brands,
    this.business,
    this.user,
    this.profitLoss,
    this.cart = const [],
    this.customer,
    this.lastSale,
    this.heldCarts = const [],
    this.grossDiscount = 0,
    this.grossDiscountType = 'fixed',
    this.grossDiscountRate = 0,
    this.orderTaxId = '',
    this.allowOverselling = false,
    this.activeHeldCartId = '',
  });
  final List<Product> products;
  final List<Category> categories;
  final List<Customer> customers;
  final List<Sale> sales;
  final List<Purchase> purchases;
  final List<InventoryTransaction> inventoryTransactions;
  final List<SyncQueueItem> syncQueue;
  final List<BusinessLocation> locations;
  final List<PaymentOption> paymentOptions;
  List<PaymentOption> get checkoutPaymentOptions => paymentOptions
      .where((option) => !option.isCustom)
      .toList(growable: false);
  List<PaymentOption> get posPaymentOptions {
    final standard = checkoutPaymentOptions
        .where((option) => option.code.toLowerCase() != 'due')
        .toList(growable: true);
    if (!standard.any((option) => option.code.toLowerCase() == 'credit')) {
      standard.add(const PaymentOption(code: 'credit', label: 'Credit sale'));
    }
    return List.unmodifiable(standard);
  }

  final List<StockItem> stockItems;
  final List<LookupOption> units, taxes;
  final List<LookupOption> brands;
  final BusinessProfile? business;
  final UserProfile? user;
  final ProfitLoss? profitLoss;
  final List<CartLine> cart;
  final Customer? customer;
  // A customer returned by online search may be selected before bulk sync.
  bool get hasCheckoutCustomer =>
      customers.isNotEmpty || customer?.hasValidBackendId == true;
  final Sale? lastSale;
  final List<HeldCart> heldCarts;
  final String activeHeldCartId;
  final int grossDiscount;
  final String grossDiscountType;
  final double grossDiscountRate;
  final String orderTaxId;
  double get orderTaxPercent =>
      taxes.where((tax) => tax.id == orderTaxId).firstOrNull?.value ?? 0;
  int get cartOrderTax =>
      ((maximumGrossDiscount - cartGrossDiscount) * orderTaxPercent / 100)
          .round();
  final bool allowOverselling;
  int get cartSubtotal => cart.fold<int>(0, (v, e) => v + e.subtotal);
  int get cartLineDiscount => cart.fold<int>(0, (v, e) => v + e.discount);
  int get cartTax => cart.fold<int>(0, (v, e) => v + e.tax) + cartOrderTax;
  int get maximumGrossDiscount =>
      cart.fold<int>(0, (value, line) => value + line.total);
  int get cartGrossDiscount {
    if (grossDiscountType == 'percentage') {
      if (grossDiscountRate <= 0) return 0;
      return (maximumGrossDiscount * grossDiscountRate / 100).round().clamp(
        0,
        maximumGrossDiscount,
      );
    }
    if (grossDiscount <= 0) return 0;
    if (grossDiscount >= maximumGrossDiscount) return maximumGrossDiscount;
    return grossDiscount;
  }

  int get cartDiscount => cartLineDiscount + cartGrossDiscount;
  int get cartTotal =>
      cart.fold<int>(0, (value, line) => value + line.total) -
      cartGrossDiscount +
      cartOrderTax;
  double get itemCount => cart.fold<double>(0, (v, e) => v + e.quantity);
  AppState copyWith({
    List<Product>? products,
    List<Category>? categories,
    List<Customer>? customers,
    List<Sale>? sales,
    List<Purchase>? purchases,
    List<InventoryTransaction>? inventoryTransactions,
    List<SyncQueueItem>? syncQueue,
    List<BusinessLocation>? locations,
    List<PaymentOption>? paymentOptions,
    List<StockItem>? stockItems,
    List<LookupOption>? units,
    List<LookupOption>? taxes,
    List<LookupOption>? brands,
    BusinessProfile? business,
    UserProfile? user,
    ProfitLoss? profitLoss,
    List<CartLine>? cart,
    Customer? customer,
    bool clearCustomer = false,
    Sale? lastSale,
    bool clearLastSale = false,
    List<HeldCart>? heldCarts,
    int? grossDiscount,
    String? grossDiscountType,
    double? grossDiscountRate,
    String? orderTaxId,
    bool? allowOverselling,
    String? activeHeldCartId,
  }) => AppState(
    products: products ?? this.products,
    categories: categories ?? this.categories,
    customers: customers ?? this.customers,
    sales: sales ?? this.sales,
    purchases: purchases ?? this.purchases,
    inventoryTransactions: inventoryTransactions ?? this.inventoryTransactions,
    syncQueue: syncQueue ?? this.syncQueue,
    locations: locations ?? this.locations,
    paymentOptions: paymentOptions ?? this.paymentOptions,
    stockItems: stockItems ?? this.stockItems,
    units: units ?? this.units,
    taxes: taxes ?? this.taxes,
    brands: brands ?? this.brands,
    business: business ?? this.business,
    user: user ?? this.user,
    profitLoss: profitLoss ?? this.profitLoss,
    cart: cart ?? this.cart,
    customer: clearCustomer ? null : customer ?? this.customer,
    lastSale: clearLastSale ? null : lastSale ?? this.lastSale,
    heldCarts: heldCarts ?? this.heldCarts,
    grossDiscount: grossDiscount ?? this.grossDiscount,
    grossDiscountType: grossDiscountType ?? this.grossDiscountType,
    grossDiscountRate: grossDiscountRate ?? this.grossDiscountRate,
    orderTaxId: orderTaxId ?? this.orderTaxId,
    allowOverselling: allowOverselling ?? this.allowOverselling,
    activeHeldCartId: activeHeldCartId ?? this.activeHeldCartId,
  );
}

class AppStore extends Notifier<AppState> {
  @override
  AppState build() => _seed();
  void addToCart(
    Product product, {
    List<SelectedModifier> modifiers = const [],
  }) {
    final candidate = CartLine(product: product, modifiers: modifiers);
    final i = state.cart.indexWhere((e) => e.lineId == candidate.lineId);
    final lines = [...state.cart];
    if (i < 0 && (state.allowOverselling || product.stock > 0)) {
      lines.add(candidate);
    } else if (i >= 0 &&
        (state.allowOverselling || lines[i].quantity < product.stock)) {
      final updated = lines[i].copyWith(quantity: lines[i].quantity + 1);
      lines
        ..removeAt(i)
        ..add(updated);
    }
    state = state.copyWith(cart: lines);
  }

  void quantity(String id, double delta) {
    final lines = [...state.cart];
    final i = lines.indexWhere((e) => e.lineId == id);
    if (i < 0) return;
    final q = ((lines[i].quantity + delta) * 10000).round() / 10000;
    if (q <= 0)
      lines.removeAt(i);
    else if (state.allowOverselling || q <= lines[i].product.stock) {
      final updated = lines[i].copyWith(quantity: q);
      lines[i] = updated.copyWith(
        discount: updated.discount.clamp(0, updated.subtotal),
      );
    }
    state = state.copyWith(cart: lines);
  }

  void discount(String id, int amount) {
    final lines = [...state.cart];
    final i = lines.indexWhere((e) => e.lineId == id);
    if (i < 0) return;
    final maximum = lines[i].subtotal;
    lines[i] = lines[i].copyWith(discount: amount.clamp(0, maximum));
    state = state.copyWith(cart: lines);
  }

  void unitPrice(String id, int? amount) {
    final lines = [...state.cart];
    final i = lines.indexWhere((e) => e.lineId == id);
    if (i < 0) return;
    final updated = amount == null
        ? lines[i].copyWith(clearUnitPriceOverride: true)
        : lines[i].copyWith(unitPriceOverride: amount < 0 ? 0 : amount);
    lines[i] = updated.copyWith(
      discount: updated.discount.clamp(0, updated.subtotal),
    );
    state = state.copyWith(cart: lines);
  }

  void setGrossDiscount(int amount) => state = state.copyWith(
    grossDiscount: amount.clamp(0, state.maximumGrossDiscount),
    grossDiscountType: 'fixed',
    grossDiscountRate: 0,
  );

  void setGrossDiscountPercentage(double rate) => state = state.copyWith(
    grossDiscount: 0,
    grossDiscountType: 'percentage',
    grossDiscountRate: rate.clamp(0, 100),
  );

  void remove(String id) => state = state.copyWith(
    cart: state.cart.where((e) => e.lineId != id).toList(),
  );
  void clearCart() => state = state.copyWith(
    orderTaxId: '',
    cart: [],
    clearCustomer: true,
    grossDiscount: 0,
    grossDiscountType: 'fixed',
    grossDiscountRate: 0,
    activeHeldCartId: '',
  );
  void setOrderTax(String id) => state = state.copyWith(orderTaxId: id);
  void replaceTaxes(List<LookupOption> taxes) {
    final selectedExists = taxes.any((tax) => tax.id == state.orderTaxId);
    state = state.copyWith(
      taxes: List.unmodifiable(taxes),
      orderTaxId: selectedExists ? state.orderTaxId : '',
    );
  }

  void retainScopedOfflineSales(Set<String> visibleIds) {
    bool foreign(Sale sale) => sale.serverId == null &&
        sale.syncStatus == SyncStatus.pending && !visibleIds.contains(sale.localId);
    final sales = state.sales.where((sale) => !foreign(sale)).toList();
    final clear = state.lastSale != null && foreign(state.lastSale!);
    if (clear || sales.length != state.sales.length) {
      state = state.copyWith(sales: sales, clearLastSale: clear);
    }
  }

  void clearCashierContext() => state = state.copyWith(
    clearLastSale: true,
    sales: state.sales.where((sale) => sale.serverId != null ||
        sale.syncStatus != SyncStatus.pending).toList(),
    orderTaxId: '',
    cart: [],
    heldCarts: [],
    clearCustomer: true,
    grossDiscount: 0,
    grossDiscountType: 'fixed',
    grossDiscountRate: 0,
  );
  void holdCart() {
    if (state.cart.isEmpty) return;
    final now = DateTime.now();
    final customer =
        state.customer ??
        state.customers.firstOrNull ??
        const Customer(id: 'walkin', name: 'Walk-in Customer');
    final existingIndex = state.heldCarts.indexWhere(
      (held) => held.id == state.activeHeldCartId,
    );
    final held = existingIndex >= 0
        ? state.heldCarts[existingIndex].copyWith(
            lines: [...state.cart],
            customer: customer,
            updatedAt: now,
            grossDiscount: state.cartGrossDiscount,
            grossDiscountType: state.grossDiscountType,
            grossDiscountRate: state.grossDiscountRate,
            orderTaxId: state.orderTaxId,
          )
        : HeldCart(
            id: 'ORD-${now.microsecondsSinceEpoch}',
            lines: [...state.cart],
            customer: customer,
            createdAt: now,
            updatedAt: now,
            grossDiscount: state.cartGrossDiscount,
            grossDiscountType: state.grossDiscountType,
            grossDiscountRate: state.grossDiscountRate,
            orderTaxId: state.orderTaxId,
          );
    final heldCarts = existingIndex >= 0
        ? [held, ...state.heldCarts.where((item) => item.id != held.id)]
        : [held, ...state.heldCarts];
    state = state.copyWith(
      heldCarts: heldCarts,
      cart: [],
      orderTaxId: '',
      grossDiscount: 0,
      grossDiscountType: 'fixed',
      grossDiscountRate: 0,
      clearCustomer: true,
      activeHeldCartId: '',
    );
  }

  void resumeLastHeldCart() {
    if (state.heldCarts.isEmpty || state.cart.isNotEmpty) return;
    state = state.copyWith(
      orderTaxId: state.heldCarts.first.orderTaxId,
      cart: [...state.heldCarts.first.lines],
      grossDiscount: state.heldCarts.first.grossDiscount,
      grossDiscountType: state.heldCarts.first.grossDiscountType,
      grossDiscountRate: state.heldCarts.first.grossDiscountRate,
      customer: state.heldCarts.first.customer,
      activeHeldCartId: state.heldCarts.first.id,
    );
  }

  void resumeHeldCart(int index) {
    if (state.cart.isNotEmpty || index < 0 || index >= state.heldCarts.length) {
      return;
    }
    final held = state.heldCarts[index];
    state = state.copyWith(
      orderTaxId: held.orderTaxId,
      cart: [...held.lines],
      grossDiscount: held.grossDiscount,
      grossDiscountType: held.grossDiscountType,
      grossDiscountRate: held.grossDiscountRate,
      customer: held.customer,
      activeHeldCartId: held.id,
    );
  }

  void markHeldCartPrinted(String id) {
    state = state.copyWith(
      heldCarts: state.heldCarts
          .map(
            (held) => held.id == id
                ? held.copyWith(
                    printRevision: held.printRevision + 1,
                    updatedAt: DateTime.now(),
                  )
                : held,
          )
          .toList(growable: false),
    );
  }

  void removeHeldCart(int index) {
    if (index < 0 || index >= state.heldCarts.length) return;
    state = state.copyWith(
      heldCarts: [
        ...state.heldCarts.take(index),
        ...state.heldCarts.skip(index + 1),
      ],
    );
  }

  void selectCustomer(Customer value) =>
      state = state.copyWith(customer: value);
  void addCustomer(Customer customer) =>
      state = state.copyWith(customers: [...state.customers, customer]);
  void updateCustomer(Customer customer) => state = state.copyWith(
    customers: state.customers
        .map((item) => item.id == customer.id ? customer : item)
        .toList(growable: false),
  );
  void addUnit(LookupOption unit) =>
      state = state.copyWith(units: [...state.units, unit]);
  void replaceCategories(List<Category> categories) =>
      state = state.copyWith(categories: categories);
  void removeProduct(String id) => state = state.copyWith(
    products: state.products.where((product) => product.id != id).toList(),
  );
  void replaceProducts(List<Product> products) =>
      state = state.copyWith(products: products);
  void upsertProduct(Product product) {
    final exists = state.products.any((item) => item.id == product.id);
    state = state.copyWith(
      products: exists
          ? state.products
                .map((item) => item.id == product.id ? product : item)
                .toList(growable: false)
          : [product, ...state.products],
      cart: state.cart
          .map(
            (line) => line.product.id == product.id
                ? line.copyWith(product: product)
                : line,
          )
          .toList(growable: false),
    );
  }

  void upsertProducts(List<Product> products) {
    final byId = {for (final item in state.products) item.id: item};
    for (final item in products) byId[item.id] = item;
    state = state.copyWith(products: byId.values.toList(growable: false));
  }

  void applySaleReturn(Sale sale, Map<String, int> quantities) {
    final returnedByProduct = <String, int>{};
    final updatedItems = sale.items
        .map((line) {
          final returnedNow = quantities[line.sellLineId] ?? 0;
          if (returnedNow <= 0) return line;
          returnedByProduct.update(
            line.product.id,
            (value) => value + returnedNow,
            ifAbsent: () => returnedNow,
          );
          return line.copyWith(
            quantityReturned: (line.quantityReturned + returnedNow).clamp(
              0,
              line.quantity,
            ),
          );
        })
        .toList(growable: false);
    final updatedSale = sale.copyWith(items: updatedItems);
    final sales = state.sales
        .map(
          (item) =>
              item.localId == sale.localId ||
                  (sale.serverId != null && item.serverId == sale.serverId)
              ? updatedSale
              : item,
        )
        .toList(growable: false);
    final products = state.products
        .map(
          (product) => returnedByProduct.containsKey(product.id)
              ? product.copyWith(
                  stock: product.stock + returnedByProduct[product.id]!,
                )
              : product,
        )
        .toList(growable: false);
    state = state.copyWith(
      sales: sales,
      products: products,
      lastSale: state.lastSale?.localId == sale.localId ? updatedSale : null,
    );
  }

  void replaceCatalog(List<Product> products, List<Category> categories) =>
      state = state.copyWith(products: products, categories: categories);

  void setAllowOverselling(bool enabled) =>
      state = state.copyWith(allowOverselling: enabled);

  void updateBusinessSettings(BusinessSettings settings) {
    final current = state.business;
    if (current == null) return;
    state = state.copyWith(
      business: BusinessProfile(
        name: settings.name,
        nameEn: current.nameEn,
        nameAr: current.nameAr,
        currencyCode: current.currencyCode,
        currencySymbol: current.currencySymbol,
        timeZone: current.timeZone,
        taxLabel: current.taxLabel,
        taxNumber: settings.taxNumber,
        allowOverselling: current.allowOverselling,
      ),
    );
  }

  void setCheckoutPaymentOptions(List<PaymentOption> options) {
    state = state.copyWith(paymentOptions: List.unmodifiable(options));
  }

  void restoreOfflineCatalog({
    required List<Product> products,
    required List<Category> categories,
    required List<Customer> customers,
    required List<BusinessLocation> locations,
    required List<PaymentOption> paymentOptions,
    required List<LookupOption> taxes,
    bool allowOverselling = false,
  }) => state = state.copyWith(
    products: products,
    categories: categories,
    customers: customers,
    locations: locations,
    paymentOptions: paymentOptions,
    taxes: taxes,
    allowOverselling: allowOverselling,
  );

  void replaceOnlineProducts(List<Product> products) =>
      state = state.copyWith(products: products);

  void replaceOnlineCustomers(List<Customer> customers) =>
      state = state.copyWith(customers: customers);

  void replaceOnlineCatalog(List<Product> products, List<Customer> customers) =>
      state = state.copyWith(products: products, customers: customers);

  void replaceRemoteData({
    required List<Product> products,
    required List<Category> categories,
    required List<Customer> customers,
    required List<Sale> sales,
    required List<BusinessLocation> locations,
    required List<PaymentOption> paymentOptions,
    required List<StockItem> stockItems,
    required BusinessProfile business,
    required UserProfile user,
    required ProfitLoss profitLoss,
    required List<LookupOption> units,
    required List<LookupOption> taxes,
    required List<LookupOption> brands,
  }) => state = state.copyWith(
    products: products,
    categories: categories,
    customers: customers,
    sales: sales,
    locations: locations,
    paymentOptions: paymentOptions,
    stockItems: stockItems,
    business: business,
    allowOverselling: business.allowOverselling,
    user: user,
    profitLoss: profitLoss,
    units: units,
    taxes: taxes,
    brands: brands,
  );

  void replaceRemoteInsights({
    required List<Sale> sales,
    required List<StockItem> stockItems,
    required ProfitLoss profitLoss,
  }) => state = state.copyWith(
    sales: _keepPendingLocalSales(sales),
    stockItems: stockItems,
    profitLoss: profitLoss,
  );

  List<Sale> _keepPendingLocalSales(List<Sale> remote) => [
    ...state.sales.where(
      (sale) => sale.serverId == null && sale.syncStatus == SyncStatus.pending,
    ),
    ...remote,
  ];

  void replaceSales(List<Sale> sales) =>
      state = state.copyWith(sales: _keepPendingLocalSales(sales));

  void addQueuedKitchenSale(Sale sale) => state = state.copyWith(
    sales: [sale, ...state.sales.where((item) => item.localId != sale.localId)],
    lastSale: sale,
  );

  Sale checkout(
    String method, {
    List<PaymentAllocation> payments = const [],
    String? serverId,
    String? invoiceNo,
    String locationId = '',
    bool hasCustomerAdvance = false,
  }) {
    final now = DateTime.now();
    final customer = state.customer ?? state.customers.first;
    final sale = Sale(
      localId: 'sale-${now.microsecondsSinceEpoch}',
      invoiceNo: invoiceNo ?? 'Pending',
      serverId: serverId,
      createdAt: now,
      updatedAt: now,
      customer: customer,
      items: [...state.cart],
      paymentMethod: method,
      payments: payments,
      total: state.cartTotal,
      tax: state.cartTax,
      discount: state.cartDiscount,
      grossDiscountType: state.grossDiscountType,
      grossDiscountRate: state.grossDiscountRate,
      syncStatus: serverId == null ? SyncStatus.pending : SyncStatus.synced,
      locationId: locationId,
      hasCustomerAdvance: hasCustomerAdvance,
    );
    var products = [...state.products];
    for (final line in state.cart) {
      products = products
          .map(
            (p) => p.id == line.product.id
                ? p.copyWith(stock: p.stock - line.quantity)
                : p,
          )
          .toList();
    }
    state = state.copyWith(
      products: products,
      sales: [sale, ...state.sales],
      heldCarts: state.activeHeldCartId.isEmpty
          ? state.heldCarts
          : state.heldCarts
                .where((held) => held.id != state.activeHeldCartId)
                .toList(growable: false),
      cart: [],
      clearCustomer: true,
      lastSale: sale,
      orderTaxId: '',
      grossDiscount: 0,
      grossDiscountType: 'fixed',
      grossDiscountRate: 0,
      activeHeldCartId: '',
    );
    return sale;
  }

  void applyOfflineSyncOutcome({
    required String localSaleId,
    required SyncStatus status,
    String? serverId,
    String? invoiceNo,
    String? zatcaStatus,
  }) {
    Sale? updated;
    final sales = state.sales
        .map((sale) {
          if (sale.localId != localSaleId) return sale;
          updated = sale.copyWith(
            serverId: serverId,
            invoiceNo: invoiceNo,
            syncStatus: status,
            zatcaStatus: zatcaStatus,
          );
          return updated!;
        })
        .toList(growable: false);
    state = state.copyWith(
      sales: sales,
      lastSale: state.lastSale?.localId == localSaleId
          ? updated
          : state.lastSale,
    );
  }
}

AppState _seed() {
  return AppState(
    products: const [],
    categories: const [],
    customers: const [Customer(id: 'walkin', name: 'Walk-in Customer')],
    sales: const [],
    purchases: const [],
    inventoryTransactions: const [],
    syncQueue: const [],
    locations: const [],
    paymentOptions: const [],
    stockItems: const [],
    units: const [],
    taxes: const [],
    brands: const [],
  );
}
