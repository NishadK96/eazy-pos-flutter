import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart'
    show compute, defaultTargetPlatform, TargetPlatform, kIsWeb, ValueNotifier;
import '../../../apis/catalog_download.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../../config.dart';
import '../../../apis/api.dart';
import '../../../core/network/api_provider.dart';
import '../../../shared/models/entities.dart';
import '../../../core/utils/money.dart';
import '../../../core/storage/windows_cache.dart';
import '../../auth/auth_controller.dart';
import '../../cash_register/presentation/cash_register_controller.dart';
import '../../store/app_store.dart';
import '../../offline_pos/presentation/offline_pos_controller.dart';
import '../../settings/application/pos_operating_mode_controller.dart';
import '../data/eazyerp_backend_repository.dart';
import '../domain/backend_repository.dart';

final _backendSessionProvider = Provider((ref) {
  final auth = ref.watch(authControllerProvider);
  final token = auth.asData?.value;
  return (
    ready: auth.hasValue,
    signedIn: token != null && token.isNotEmpty,
    offline: token == 'offline-local-session',
    revision: ref.read(authControllerProvider.notifier).sessionRevision,
  );
});

final backendControllerProvider = AsyncNotifierProvider<BackendController, void>(
  BackendController.new,
  // Startup lookups have their own bounded retries. Leave a failed full sync
  // on the diagnostic screen until the cashier chooses Retry.
  retry: (_, _) => null,
);

class BackendController extends AsyncNotifier<void> {
  String? _pendingSaleFingerprint;
  String? _pendingClientTransactionId;
  String? _pendingQuotationFingerprint;
  String? _pendingQuotationTransactionId;
  int _insightsGeneration = 0;
  final catalogStatus =
      ValueNotifier<({String message, void Function()? retry})?>(null);

  void _requireAdvancePermissions() {
    final access = ref.read(posRoleAccessProvider).asData?.value.access;
    if (access?.isAdmin == true) return;
    final permissions = access?.permissions ?? const <String>{};
    if (!permissions.contains('sell.payments') ||
        !permissions.contains('accounting.create_receipt_voucher')) {
      throw const ApiException(
        'Customer advances require Sell Payments and Receipt Voucher permissions.',
        statusCode: 403,
      );
    }
  }

  bool _forceCatalogRefresh = false;
  final productSyncHistory = ValueNotifier<List<String>>(const []);
  bool _startupRetry = false;

  void retryStartup() {
    _startupRetry = true;
    ref.invalidateSelf();
  }

  Future<void> refreshBusinessData() async {
    _forceCatalogRefresh = true;
    ref.invalidateSelf();
    await future;
  }

  @override
  Future<void> build() async {
    final forceRefresh = _forceCatalogRefresh;
    _forceCatalogRefresh = false;
    final startupRetry = _startupRetry;
    _startupRetry = false;
    final generation = ++_insightsGeneration;
    _productsSavedDuringRefresh = null;
    final background =
        !kIsWeb && defaultTargetPlatform == TargetPlatform.windows;
    if (background) {
      scheduleMicrotask(() {
        if (ref.mounted && generation == _insightsGeneration)
          catalogStatus.value = null;
      });
    }
    // A rotated access token keeps the same account and startup data.
    ref.watch(_backendSessionProvider);
    final token = await ref.read(authControllerProvider.future);
    final store = ref.read(appStoreProvider.notifier);
    if (token == null || token.isEmpty) {
      store.replaceCatalog(const [], const []);
      return;
    }
    if (token == 'offline-local-session') {
      final cached = await ref.read(offlinePosControllerProvider.future);
      if (!cached.catalog.isNotEmpty) {
        throw const ApiException(
          'Offline data is unavailable. Connect once and synchronize this device.',
        );
      }
      return;
    }
    try {
      final api = ref.read(apiProvider);
      final sessionId = await ref
          .read(authControllerProvider.notifier)
          .catalogSessionId();
      final cacheKey = sessionId == null
          ? null
          : 'startup.catalog.v1.${Config.baseUrl}.$sessionId';
      SharedPreferences? prefs;
      List<Product>? cachedProducts;
      List<Customer>? cachedCustomers;
      DateTime? cachedAt;
      DateTime? productsSavedAt;
      List<Map<String, dynamic>>? savedProductRows;
      List<Map<String, dynamic>>? savedCustomerRows;
      var cacheReadFailed = false;
      try {
        if (cacheKey != null) {
          prefs = await SharedPreferences.getInstance();
          final raw = prefs.getString(cacheKey) ?? await readWindowsCache(cacheKey);
          if (raw != null) {
            final data = (raw.length >= 512000
                ? await compute(_decodeStartupCatalog, raw)
                : _decodeStartupCatalog(raw));
            final products = api.decodeCatalogProducts(
              (data['products'] as List).cast<Map<String, dynamic>>(),
            );
            final customers = api.decodeCatalogCustomers(
              (data['customers'] as List).cast<Map<String, dynamic>>(),
            );
            cachedProducts = products;
            cachedCustomers = customers;
            cachedAt = DateTime.tryParse('${data['saved_at']}');
            productsSavedAt =
                DateTime.tryParse('${data['products_saved_at']}') ?? cachedAt;
            savedProductRows = (data['products'] as List).cast<Map<String, dynamic>>();
            savedCustomerRows = (data['customers'] as List).cast<Map<String, dynamic>>();
          }
        }
      } catch (_) {
        cacheReadFailed = true;
      }
      if (!ref.mounted || generation != _insightsGeneration) return;
      final rows = <String, List<Map<String, dynamic>>>{};
      final snapshot = await ref
          .read(backendRepositoryProvider)
          .load(
            token,
            cachedProducts:
                cachedProducts ?? (background ? const <Product>[] : null),
            cachedCustomers:
                cachedCustomers ?? (background ? const <Customer>[] : null),
            onCatalogLoaded: (kind, data) => rows[kind] = data,
          );
      if (!ref.mounted || generation != _insightsGeneration) return;
      configureCurrency(snapshot.business.currencySymbol);
      store.replaceRemoteData(
        products: snapshot.products,
        categories: snapshot.categories,
        customers: snapshot.customers,
        sales: snapshot.sales,
        locations: snapshot.locations,
        paymentOptions: snapshot.paymentOptions,
        stockItems: snapshot.stockItems,
        business: snapshot.business,
        user: snapshot.user,
        profitLoss: snapshot.profitLoss,
        units: snapshot.units,
        taxes: snapshot.taxes,
        brands: snapshot.brands,
      );
      bool fresh(DateTime? saved) {
        if (forceRefresh || saved == null) return false;
        final age = DateTime.now().difference(saved);
        return !age.isNegative && age < const Duration(hours: 24);
      }
      if (background && (!fresh(cachedAt) || !fresh(productsSavedAt))) {
        final trigger = forceRefresh
            ? 'Manual refresh'
            : startupRetry
            ? 'Startup retry'
            : generation == 1
            ? 'Startup'
            : 'Session reload';
        final cacheReason = cacheKey == null
            ? 'cache unavailable'
            : cacheReadFailed
            ? 'unreadable cache'
            : savedProductRows == null
            ? 'no cached products'
            : productsSavedAt == null
            ? 'missing cache date'
            : productsSavedAt.isAfter(DateTime.now())
            ? 'future cache date'
            : 'cache expired';
        _startWindowsCatalog(
          generation,
          prefs,
          cacheKey,
          reason: forceRefresh ? trigger : '$trigger: $cacheReason',
          hasCachedProducts: cachedProducts?.isNotEmpty == true &&
              snapshot.products.isNotEmpty,
          recentProductRows: fresh(productsSavedAt) ? savedProductRows : null,
          cachedProducts: cachedProducts ?? const [],
          savedCustomerRows: savedCustomerRows ?? const [],
          customersSavedAt: cachedAt,
        );
        if (cachedProducts == null) return;
      } else if (prefs != null && cacheKey != null) {
        if (rows.length == 2) {
          unawaited(_persistCatalog(prefs, cacheKey, rows));
        } else if (!background && (cachedAt == null ||
            DateTime.now().difference(cachedAt) >= const Duration(minutes: 5))) {
          unawaited(_refreshCatalog(token, generation, prefs, cacheKey));
        }
      }
      unawaited(
        _refreshInsights(
          token,
          generation: generation,
          products: snapshot.products,
          customers: snapshot.customers,
        ),
      );
    } on ApiException catch (error) {
      if (error.statusCode == 401) {
        await ref.read(authControllerProvider.notifier).logout();
        rethrow;
      }
      final cached = await ref.read(offlinePosControllerProvider.future);
      if (!cached.catalog.isNotEmpty) rethrow;
    } catch (_) {
      final cached = await ref.read(offlinePosControllerProvider.future);
      if (!cached.catalog.isNotEmpty) rethrow;
    }
  }

  void _startWindowsCatalog(
    int generation,
    SharedPreferences? prefs,
    String? key, {
    required bool hasCachedProducts,
    required String reason,
    required List<Map<String, dynamic>>? recentProductRows,
    required List<Product> cachedProducts,
    required List<Map<String, dynamic>> savedCustomerRows,
    required DateTime? customersSavedAt,
  }) {
    bool active() => ref.mounted && generation == _insightsGeneration;
    void report(String message, [void Function()? retry]) {
      if (active()) catalogStatus.value = (message: message, retry: retry);
    }

    var productReason = reason;
    final download = CatalogDownload(active, (kind, count, total) {
      final suffix = kind == 'products' ? ' · $productReason' : '';
      report('Syncing $kind  $count${total == null ? "" : " / $total"}$suffix');
    }, key: key);
    var busy = false;
    bool online() =>
        ref.read(offlinePosControllerProvider).asData?.value.offlineCheckout !=
        true;
    var readyRows = recentProductRows;
    final products = <Product>[if (recentProductRows != null) ...cachedProducts];
    var published = recentProductRows != null;
    Future<void> run() async {
      if (busy || !active()) return;
      busy = true;
      var step = 'products';
      report(readyRows == null ? 'Syncing products… · $productReason' : 'Syncing customers…');
      try {
        final api = ref.read(apiProvider);
        final token = await _token();
        download.check();
        final fetchedProducts = readyRows == null;
        if (fetchedProducts) {
          _productsSavedDuringRefresh ??= {};
          final store = ref.read(appStoreProvider);
          final entry = '${DateTime.now().toUtc().toIso8601String()} | $productReason'
              ' | products=${store.products.length} | cart lines=${store.cart.length}';
          productSyncHistory.value = [entry, ...productSyncHistory.value.take(9)];
          final rows = await api.productCatalogRows(token, download: download);
          download.check();
          report('Preparing products… · $productReason');
          products.clear();
          for (var i = 0; i < rows.length; i += 250) {
            products.addAll(
              api.decodeCatalogProducts(
                rows.sublist(i, min(i + 250, rows.length)),
              ),
            );
            await Future<void>.delayed(Duration.zero);
            download.check();
          }
          readyRows = rows;
          await download.completeResource('products');
          download.check();
        }
        if (!published && online()) {
          final store = ref.read(appStoreProvider.notifier);
          final saved = _productsSavedDuringRefresh;
          if (saved != null && saved.isNotEmpty) {
            final merged = {for (final product in products) product.id: product};
            merged.addAll(saved);
            products
              ..clear()
              ..addAll(merged.values);
          }
          store.replaceOnlineProducts(products);
          _productsSavedDuringRefresh = null;
          published = true;
        }
        if (fetchedProducts && prefs != null && key != null) {
          await _persistCatalog(prefs, key, {
            'products': readyRows!,
            'customers': savedCustomerRows,
          }, productsOnly: true, customersSavedAt: customersSavedAt);
          download.check();
        }
        step = 'customers';
        report('Syncing customers…');
        final customerRows = await api.customerCatalogRows(
          token,
          download: download,
        );
        download.check();
        final customers = <Customer>[];
        for (var i = 0; i < customerRows.length; i += 250) {
          customers.addAll(
            api.decodeCatalogCustomers(
              customerRows.sublist(i, min(i + 250, customerRows.length)),
            ),
          );
          await Future<void>.delayed(Duration.zero);
          download.check();
        }
        if (online()) {
          final store = ref.read(appStoreProvider.notifier);
          if (!published) store.replaceOnlineProducts(products);
          store.replaceOnlineCustomers(customers);
        }
        if (prefs != null && key != null) {
          await _persistCatalog(prefs, key, {
            'products': readyRows!,
            'customers': customerRows,
          });
        }
        download.check();
        await download.complete();
        if (!active()) return;
        catalogStatus.value = null;
        unawaited(
          _refreshInsights(
            token,
            generation: generation,
            products: products,
            customers: customers,
          ),
        );
      } catch (error) {
        if (!active()) return;
        if (step == 'customers' &&
            error is ApiException &&
            error.statusCode == 403) {
          if (online()) {
            ref
                .read(appStoreProvider.notifier)
                .replaceOnlineCustomers(const []);
          }
          report(
            'Customer access denied (HTTP 403). Check ERP permissions.',
            run,
          );
          return;
        }
        final detail = error is CatalogPageTimeout
            ? ' on page ${error.page}'
            : error is ApiException && error.statusCode != null
            ? ' (HTTP ${error.statusCode})'
            : '';
        if (step == 'products') productReason = 'Retry after failure ($reason)';
        if (step == 'products' && hasCachedProducts) {
          report(
            'Saved products are available. Could not refresh products$detail.',
            run,
          );
        } else {
          report('Could not sync $step$detail', run);
        }
      } finally {
        busy = false;
      }
    }

    unawaited(run());
  }

  Future<void> _persistCatalog(
    SharedPreferences prefs,
    String key,
    Map<String, List<Map<String, dynamic>>> rows, {
    bool productsOnly = false,
    DateTime? customersSavedAt,
  }) async {
    try {
      final generation = _insightsGeneration;
      final now = DateTime.now().toIso8601String();
      final payload = {
        ...rows,
        'saved_at': productsOnly ? customersSavedAt?.toIso8601String() : now,
        'products_saved_at': now,
      };
      final encoded = (rows['products']?.length ?? 0) >= 500
          ? await compute(_encodeStartupCatalog, payload)
          : jsonEncode(payload);
      if (ref.mounted && generation == _insightsGeneration) {
        if (!await writeWindowsCache(key, encoded)) {
          await prefs.setString(key, encoded);
        }
      }
    } catch (_) {
      // Browser or device storage can be full. The in-memory catalog is usable.
    }
  }

  Future<void> _refreshCatalog(
    String token,
    int generation,
    SharedPreferences prefs,
    String key,
  ) async {
    await Future<void>.delayed(const Duration(seconds: 2));
    if (!ref.mounted || generation != _insightsGeneration) return;
    try {
      final api = ref.read(apiProvider);
      final productRows = await api.productCatalogRows(token);
      if (!ref.mounted || generation != _insightsGeneration) return;
      final customerRows = await api.customerCatalogRows(token);
      if (!ref.mounted || generation != _insightsGeneration) return;
      final products = api.decodeCatalogProducts(productRows);
      final customers = api.decodeCatalogCustomers(customerRows);
      ref
          .read(appStoreProvider.notifier)
          .replaceOnlineCatalog(products, customers);
      await _persistCatalog(prefs, key, {
        'products': productRows,
        'customers': customerRows,
      });
    } catch (_) {
      // Keep the last complete catalog if any page fails.
    }
  }

  Future<void> _refreshInsights(
    String token, {
    required int generation,
    required List<Product> products,
    required List<Customer> customers,
  }) async {
    try {
      final insights = await ref
          .read(backendRepositoryProvider)
          .loadInsights(token, products, customers);
      if (!ref.mounted || generation != _insightsGeneration) return;
      ref
          .read(appStoreProvider.notifier)
          .replaceRemoteInsights(
            sales: insights.sales,
            stockItems: insights.stockItems,
            profitLoss: insights.profitLoss,
          );
    } on ApiException catch (error) {
      if (error.statusCode == 401 &&
          ref.mounted &&
          generation == _insightsGeneration) {
        await ref.read(authControllerProvider.notifier).logout();
      }
    } catch (_) {
      // Dashboard insights can be refreshed later without blocking sign-in.
    }
  }

  Future<List<Product>> lookupProducts(
    String query, {
    bool skuOnly = false,
  }) async => ref
      .read(apiProvider)
      .searchProducts(await _token(), query: query, skuOnly: skuOnly);

  Future<List<Customer>> lookupCustomers(String query) async =>
      ref.read(apiProvider).searchCustomers(await _token(), query: query);

  Future<({int total, int invoices})> loadSalesHistorySummary({
    String? startDate,
    String? endDate,
  }) async => ref
      .read(apiProvider)
      .salesHistorySummary(
        await _token(),
        startDate: startDate,
        endDate: endDate,
      );

  Future<void> refreshSalesHistory() async {
    final result = await loadSalesPage(1, 25);
    _mergeSalesHistory(result.items);
  }

  Future<({List<Sale> items, int lastPage, int total})> loadSalesPage(
    int page,
    int perPage, {
    String? startDate,
    String? endDate,
  }) async {
    final current = ref.read(appStoreProvider);

    Future<({List<Sale> items, int lastPage, int total})> load(String token) =>
        ref
            .read(apiProvider)
            .salesPage(
              token,
              current.products,
              current.customers,
              page: page,
              perPage: perPage,
              startDate: startDate,
              endDate: endDate,
            );

    final token = await ref.read(authControllerProvider.future);
    if (token == null || token.isEmpty) {
      throw const ApiException('Sign in to refresh sales history.');
    }
    if (token == 'offline-local-session') {
      throw const ApiException(
        'Connect to the server to refresh sales history.',
      );
    }

    try {
      return await load(token);
    } on ApiException catch (error) {
      if (error.statusCode != 401) rethrow;
      final refreshed = await ref
          .read(authControllerProvider.notifier)
          .refreshAccessToken();
      return load(refreshed);
    }
  }

  Future<({List<StockItem> items, int lastPage})> loadStockReportPage(
    int page,
  ) async {
    final api = ref.read(apiProvider);
    final token = await _token();
    try {
      return await api.stockReportPage(token, page);
    } on ApiException catch (error) {
      if (error.statusCode != 401) rethrow;
      final refreshed = await ref
          .read(authControllerProvider.notifier)
          .refreshAccessToken();
      return api.stockReportPage(refreshed, page);
    }
  }

  Future<List<Sale>> loadQuotations() async {
    final current = ref.read(appStoreProvider);

    Future<List<Sale>> load(String token) => ref
        .read(apiProvider)
        .quotations(token, current.products, current.customers);

    var token = await _token();
    try {
      return await load(token);
    } on ApiException catch (error) {
      if (error.statusCode != 401) rethrow;
      token = await ref
          .read(authControllerProvider.notifier)
          .refreshAccessToken();
      return load(token);
    }
  }

  Future<List<QuotationEditLine>> loadQuotationEditLines(String id) async =>
      ref.read(apiProvider).quotationEditLines(await _token(), id);

  Future<int> updateQuotation(
    Sale quotation,
    List<QuotationEditLine> original,
    List<QuotationEditLine> edited, {
    Map<String, String> details = const {},
    void Function(List<String>)? onUnconfirmedDetails,
  }) async {
    final access = (await ref.read(posRoleAccessProvider.future)).access;
    if (!(access.allows('quotation.update') || access.allows('sell.update')) ||
        !access.allowsLocation(quotation.locationId)) {
      throw const ApiException(
        'You do not have permission to edit this quotation.',
      );
    }
    final originalById = {for (final line in original) line.id: line};
    if (!access.allows('edit_product_price_from_pos_screen') &&
        edited.any((line) {
          final product = line.newProduct;
          final originalPrice = product == null
              ? double.parse(originalById[line.id]!.unitPriceIncludingTax)
              : CartLine(product: product).unitPriceIncludingTax / 100;
          return double.parse(line.unitPriceIncludingTax) != originalPrice;
        })) {
      throw const ApiException(
        'You do not have permission to change item prices.',
      );
    }
    final api = ref.read(apiProvider);
    final token = await _token();
    final id = quotation.serverId!;
    final latest = await api.quotationEditLines(token, id);
    if (latest.length != original.length ||
        latest.any((line) {
          final previous = originalById[line.id];
          return previous == null ||
              previous.quantity != line.quantity ||
              previous.unitPriceIncludingTax != line.unitPriceIncludingTax ||
              jsonEncode(previous.modifiers) != jsonEncode(line.modifiers);
        })) {
      throw const ApiException(
        'This quotation changed while you were editing it. Close and reopen it.',
      );
    }
    return api.updateQuotation(
      token,
      id,
      edited,
      details: details,
      onUnconfirmedDetails: onUnconfirmedDetails,
    );
  }

  Future<int> quotationAvailableAdvance(Sale quotation) async {
    final api = ref.read(apiProvider);
    final token = await _token();
    final contactId = int.parse(quotation.customer.id);
    final locationId = int.parse(quotation.locationId);
    var available = 0;
    final seen = <int>{};
    for (var page = 1; ; page++) {
      final result = await api.customerAdvances(
        token,
        contactId: contactId,
        locationId: locationId,
        page: page,
      );
      for (final advance in result.items) {
        if (advance.quotationId == quotation.serverId && seen.add(advance.id)) {
          available += max(0, advance.remainingMinor);
        }
      }
      if (page >= result.lastPage || result.items.isEmpty) return available;
    }
  }

  void _mergeSalesHistory(List<Sale> remoteSales) {
    final localSales = ref.read(appStoreProvider).sales;
    final merged = <Sale>[];
    final identities = <String>{};

    String identity(Sale sale) => sale.serverId?.isNotEmpty == true
        ? 'server:${sale.serverId}'
        : 'local:${sale.localId}';

    // Prefer the server representation when it is available, but retain
    // newly completed/offline sales that have not appeared in the history
    // endpoint yet.
    for (final sale in [...remoteSales, ...localSales]) {
      if (identities.add(identity(sale))) merged.add(sale);
    }
    merged.sort((a, b) => b.createdAt.compareTo(a.createdAt));
    ref.read(appStoreProvider.notifier).replaceSales(merged);
  }

  Future<Customer> createCustomer({
    required String name,
    required String mobile,
    String email = '',
    String taxNumber = '',
    String businessName = '',
    String commercialRegistrationNumber = '',
    String addressLine1 = '',
    String addressLine2 = '',
    String city = '',
    String state = '',
    String country = '',
    String zipCode = '',
    String landmark = '',
    String streetName = '',
    String buildingNumber = '',
    String additionalNumber = '',
    String customField1 = '',
    String customField2 = '',
    String customField3 = '',
    String customField4 = '',
    String contactId = '',
    String prefix = '',
    String middleName = '',
    String lastName = '',
    String alternateNumber = '',
    String landline = '',
    String dateOfBirth = '',
    String customerGroupId = '',
    String payTermNumber = '',
    String payTermType = 'days',
    String shippingAddress = '',
    String position = '',
  }) async {
    final token = await _token();
    final repository = ref.read(backendRepositoryProvider);
    final store = ref.read(appStoreProvider.notifier);
    final customer = await repository.createCustomer(
      accessToken: token,
      name: name,
      mobile: mobile,
      email: email,
      taxNumber: taxNumber,
      businessName: businessName,
      commercialRegistrationNumber: commercialRegistrationNumber,
      addressLine1: addressLine1,
      addressLine2: addressLine2,
      city: city,
      state: state,
      country: country,
      zipCode: zipCode,
      landmark: landmark,
      streetName: streetName,
      buildingNumber: buildingNumber,
      additionalNumber: additionalNumber,
      customField1: customField1,
      customField2: customField2,
      customField3: customField3,
      customField4: customField4,
      contactId: contactId,
      prefix: prefix,
      middleName: middleName,
      lastName: lastName,
      alternateNumber: alternateNumber,
      landline: landline,
      dateOfBirth: dateOfBirth,
      customerGroupId: customerGroupId,
      payTermNumber: payTermNumber,
      payTermType: payTermType,
      shippingAddress: shippingAddress,
      position: position,
    );
    store.addCustomer(customer);
    return customer;
  }

  Future<Customer> updateCustomer({
    required Customer customer,
    required String name,
    required String mobile,
    String email = '',
    String taxNumber = '',
    String businessName = '',
    String commercialRegistrationNumber = '',
    String addressLine1 = '',
    String addressLine2 = '',
    String city = '',
    String state = '',
    String country = '',
    String zipCode = '',
    String landmark = '',
    String streetName = '',
    String buildingNumber = '',
    String additionalNumber = '',
    String customField1 = '',
    String customField2 = '',
    String customField3 = '',
    String customField4 = '',
    String contactId = '',
    String prefix = '',
    String middleName = '',
    String lastName = '',
    String alternateNumber = '',
    String landline = '',
    String dateOfBirth = '',
    String customerGroupId = '',
    String payTermNumber = '',
    String payTermType = 'days',
    String shippingAddress = '',
    String position = '',
  }) async {
    final token = await _token();
    final repository = ref.read(backendRepositoryProvider);
    final store = ref.read(appStoreProvider.notifier);
    final updated = await repository.updateCustomer(
      accessToken: token,
      customer: customer,
      name: name,
      mobile: mobile,
      email: email,
      taxNumber: taxNumber,
      businessName: businessName,
      commercialRegistrationNumber: commercialRegistrationNumber,
      addressLine1: addressLine1,
      addressLine2: addressLine2,
      city: city,
      state: state,
      country: country,
      zipCode: zipCode,
      landmark: landmark,
      streetName: streetName,
      buildingNumber: buildingNumber,
      additionalNumber: additionalNumber,
      customField1: customField1,
      customField2: customField2,
      customField3: customField3,
      customField4: customField4,
      contactId: contactId,
      prefix: prefix,
      middleName: middleName,
      lastName: lastName,
      alternateNumber: alternateNumber,
      landline: landline,
      dateOfBirth: dateOfBirth,
      customerGroupId: customerGroupId,
      payTermNumber: payTermNumber,
      payTermType: payTermType,
      shippingAddress: shippingAddress,
      position: position,
    );
    final persistedDetail = await repository.customerDetail(
      accessToken: token,
      id: updated.id,
    );
    // Some Connector installations return only identifiers from the detail
    // endpoint. Preserve the confirmed update response instead of clearing the
    // submitted customer fields in local state.
    final persisted = persistedDetail.mergeMissingFrom(updated);
    final nameMatches = persisted.name.trim() == name.trim();
    final registrationMatches =
        commercialRegistrationNumber.trim().isEmpty ||
        persisted.commercialRegistrationNumber.trim() ==
            commercialRegistrationNumber.trim();
    if (!nameMatches || !registrationMatches) {
      throw const ApiException(
        'The backend did not confirm the updated customer name or commercial registration number. Please try again.',
      );
    }
    store.updateCustomer(persisted);
    return persisted;
  }

  Future<Customer> customerDetail(String id) async {
    final token = await _token();
    return ref
        .read(backendRepositoryProvider)
        .customerDetail(accessToken: token, id: id);
  }

  Future<Sale> checkout(
    String paymentMethod, {
    String? serviceTypeCode,
    List<PaymentAllocation> payments = const [],
    CustomerAdvance? customerAdvance,
  }) => _checkout(
    paymentMethod,
    serviceTypeCode: serviceTypeCode,
    payments: payments,
    allowTokenRefresh: true,
    customerAdvance: customerAdvance,
  );

  Future<CreatedSale> saveQuotation({
    AppState? draft,
    String? locationId,
    String? validityDate,
    String? terms,
    String? attention,
    String? deliveryDate,
    String? invoiceDate,
    String? vehicleNumber,
    String? advancePayment,
    QuotationAdvanceDraft? advance,
  }) async {
    final AppState state = draft ?? ref.read(appStoreProvider);
    if (advance != null) _requireAdvancePermissions();
    if (state.cart.isEmpty ||
        state.customers.isEmpty ||
        state.locations.isEmpty) {
      throw const ApiException(
        'Add at least one product before saving a quotation.',
      );
    }
    final quotationLocation = locationId ?? state.locations.first.id;
    if (advance != null && (advance.accountId ?? 1) <= 0) {
      throw const ApiException('Choose a receiving account for the advance.');
    }
    final token = await _token();
    final fingerprint = [
      state.customer?.id ?? state.customers.first.id,
      quotationLocation,
      for (final line in state.cart)
        '${line.lineId}:${line.product.variationId}:${line.quantity}:${line.unitPriceIncludingTax}:${line.discount}',
      state.cartGrossDiscount,
      state.orderTaxId,
      validityDate,
      deliveryDate,
      invoiceDate,
      attention,
      terms,
      vehicleNumber,
      advancePayment,
      advance?.amount,
      advance?.method,
      advance?.accountId,
      advance?.category,
      advance?.reasonCode,
      advance?.reason,
    ].join('|');
    if (_pendingQuotationFingerprint != fingerprint ||
        _pendingQuotationTransactionId == null) {
      _pendingQuotationFingerprint = fingerprint;
      _pendingQuotationTransactionId = _uuidV4();
    }
    final created = await ref
        .read(backendRepositoryProvider)
        .createSale(
          accessToken: token,
          locationId: quotationLocation,
          cashRegisterId: '',
          customer: state.customer ?? state.customers.first,
          lines: state.cart,
          paymentMethod: 'cash',
          total: state.cartTotal,
          grossDiscount: state.cartGrossDiscount,
          clientTransactionId: _pendingQuotationTransactionId!,
          isQuotation: true,
          quotationValidityDate: validityDate,
          quotationTerms: terms,
          quotationAttention: attention,
          quotationDeliveryDate: deliveryDate,
          quotationInvoiceDate: invoiceDate,
          vehicleNumber: vehicleNumber,
          quotationAdvancePayment: advancePayment,
          quotationAdvance: advance,
          orderTaxId: state.orderTaxId,
          grossDiscountType: state.grossDiscountType,
          grossDiscountRate: state.grossDiscountRate,
        );
    _pendingQuotationFingerprint = null;
    _pendingQuotationTransactionId = null;
    return created;
  }

  Future<List<QuotationAdvanceMethod>> quotationAdvancePaymentMethods(
    String locationId,
  ) async => ref
      .read(apiProvider)
      .quotationAdvancePaymentMethods(await _token(), locationId);

  Future<Sale> checkoutSplit(
    List<PaymentAllocation> payments, {
    String? serviceTypeCode,
    CustomerAdvance? customerAdvance,
  }) => checkout(
    'multiple',
    serviceTypeCode: serviceTypeCode,
    payments: payments,
    customerAdvance: customerAdvance,
  );

  Future<List<CustomerAdvance>> availableCustomerAdvances() async {
    _requireAdvancePermissions();
    final state = ref.read(appStoreProvider);
    final customer = state.customer ?? state.customers.firstOrNull;
    if (customer == null || int.tryParse(customer.id) == null) return const [];
    final register = await ref.read(cashRegisterControllerProvider.future);
    if (register == null || int.tryParse(register.locationId) == null) {
      throw const ApiException(
        'Open a cash register before applying a customer advance.',
      );
    }
    final result = await ref
        .read(backendRepositoryProvider)
        .customerAdvances(
          accessToken: await _token(),
          contactId: int.parse(customer.id),
          locationId: int.parse(register.locationId),
        );
    return result.items;
  }

  Future<CustomerAdvance> syncCustomerAdvance(int id) async {
    _requireAdvancePermissions();
    return ref
        .read(backendRepositoryProvider)
        .syncCustomerAdvance(accessToken: await _token(), id: id);
  }

  Future<Sale> _checkout(
    String paymentMethod, {
    String? serviceTypeCode,
    List<PaymentAllocation> payments = const [],
    required bool allowTokenRefresh,
    CustomerAdvance? customerAdvance,
  }) async {
    if (customerAdvance != null) _requireAdvancePermissions();
    final state = ref.read(appStoreProvider);
    if (state.cart.isEmpty ||
        !state.hasCheckoutCustomer ||
        state.locations.isEmpty) {
      throw const ApiException('Sale data is incomplete. Refresh and retry.');
    }
    try {
      final token = await _token();
      final register = await ref.read(cashRegisterControllerProvider.future);
      if (register == null) {
        throw const ApiException(
          'Open a cash register before completing this sale.',
        );
      }
      if (!state.locations.any((item) => item.id == register.locationId)) {
        throw const ApiException(
          'The open cash register does not match an available business location.',
        );
      }
      final serviceTypeId = await _resolveServiceTypeId(token, serviceTypeCode);
      final fingerprint = _saleFingerprint(
        state,
        '${payments.isEmpty ? paymentMethod : payments.map((payment) => '${payment.method}:${payment.amount}').join('|')}|advance:${customerAdvance?.id ?? ''}:${customerAdvance?.amount ?? ''}',
        register.locationId,
        register.id,
        serviceTypeCode,
      );
      if (_pendingSaleFingerprint != fingerprint ||
          _pendingClientTransactionId == null) {
        _pendingSaleFingerprint = fingerprint;
        _pendingClientTransactionId = _uuidV4();
      }
      final created = await ref
          .read(backendRepositoryProvider)
          .createSale(
            accessToken: token,
            locationId: register.locationId,
            cashRegisterId: register.id,
            customer: state.customer ?? state.customers.first,
            lines: state.cart,
            paymentMethod: paymentMethod,
            payments: payments,
            total: state.cartTotal,
            grossDiscount: state.cartGrossDiscount,
            clientTransactionId: _pendingClientTransactionId!,
            isCreditSale: paymentMethod == 'credit',
            isKitchenOrder: false,
            orderTaxId: state.orderTaxId,
            serviceTypeId: serviceTypeId,
            grossDiscountType: state.grossDiscountType,
            grossDiscountRate: state.grossDiscountRate,
            customerAdvance: customerAdvance,
          );
      _pendingSaleFingerprint = null;
      _pendingClientTransactionId = null;
      final sale = ref
          .read(appStoreProvider.notifier)
          .checkout(
            paymentMethod == 'credit' ? 'due' : paymentMethod,
            payments: payments,
            serverId: created.id,
            invoiceNo: created.invoiceNo,
            locationId: register.locationId,
            hasCustomerAdvance: customerAdvance != null,
          );
      return sale;
    } on ApiException catch (error) {
      if (error.statusCode == 401 && allowTokenRefresh) {
        try {
          await ref.read(authControllerProvider.notifier).refreshAccessToken();
          return await _checkout(
            paymentMethod,
            serviceTypeCode: serviceTypeCode,
            payments: payments,
            allowTokenRefresh: false,
            customerAdvance: customerAdvance,
          );
        } catch (_) {
          if (customerAdvance != null) rethrow;
          return await _queueOfflineSale(paymentMethod);
        }
      }
      rethrow;
    } catch (_) {
      if (customerAdvance != null) rethrow;
      return await _queueOfflineSale(paymentMethod);
    }
  }

  String _saleFingerprint(
    AppState state,
    String paymentMethod,
    String locationId,
    String cashRegisterId,
    String? serviceTypeCode,
  ) => [
    locationId,
    cashRegisterId,
    state.customer?.id ?? state.customers.first.id,
    paymentMethod,
    serviceTypeCode ?? '',
    state.cartGrossDiscount,
    state.grossDiscountType,
    state.grossDiscountRate,
    state.orderTaxId,
    for (final line in state.cart)
      '${line.product.id}:${line.product.variationId}:${line.quantity}:'
          '${line.unitPrice}:${line.discount}:'
          '${line.modifiers.map((modifier) => modifier.signature).join(',')}',
  ].join('|');

  Future<String?> _resolveServiceTypeId(
    String accessToken,
    String? serviceTypeCode,
  ) async {
    if (serviceTypeCode == null || serviceTypeCode.trim().isEmpty) return null;
    final requested = _normalizedServiceType(serviceTypeCode);
    final aliases = switch (requested) {
      'takeaway' => const {'takeaway', 'takeout', 'parcel'},
      'dinein' => const {'dinein', 'dining'},
      'delivery' => const {'delivery', 'homedelivery'},
      _ => {requested},
    };
    final options = await ref
        .read(apiProvider)
        .restaurantServiceTypes(accessToken);
    for (final option in options) {
      if (aliases.contains(_normalizedServiceType(option.name))) {
        return option.id;
      }
    }
    final backendName = switch (requested) {
      'dinein' => 'Dine In',
      'takeaway' => 'Takeaway',
      'delivery' => 'Delivery',
      _ => serviceTypeCode.trim(),
    };
    final created = await ref
        .read(apiProvider)
        .createRestaurantServiceType(
          accessToken: accessToken,
          name: backendName,
        );
    return created.id;
  }

  String _normalizedServiceType(String value) =>
      value.trim().toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');

  String _uuidV4() {
    final random = Random.secure();
    final bytes = List<int>.generate(16, (_) => random.nextInt(256));
    bytes[6] = (bytes[6] & 0x0f) | 0x40;
    bytes[8] = (bytes[8] & 0x3f) | 0x80;
    final hex = bytes.map((value) => value.toRadixString(16).padLeft(2, '0'));
    final value = hex.join();
    return '${value.substring(0, 8)}-${value.substring(8, 12)}-'
        '${value.substring(12, 16)}-${value.substring(16, 20)}-'
        '${value.substring(20)}';
  }

  Future<Sale> _queueOfflineSale(String paymentMethod) async {
    final sale = await ref
        .read(offlinePosControllerProvider.notifier)
        .queueCurrentSale(
          clientTransactionId: _pendingClientTransactionId,
          paymentMethod: paymentMethod,
        );
    _pendingSaleFingerprint = null;
    _pendingClientTransactionId = null;
    return sale;
  }

  Future<String> createSaleReturn({
    required Sale sale,
    required Map<String, int> quantities,
  }) => _createSaleReturn(
    sale: sale,
    quantities: quantities,
    allowTokenRefresh: true,
  );

  Future<String> _createSaleReturn({
    required Sale sale,
    required Map<String, int> quantities,
    required bool allowTokenRefresh,
  }) async {
    try {
      final reference = await ref
          .read(backendRepositoryProvider)
          .createSaleReturn(
            accessToken: await _token(),
            sale: sale,
            quantities: quantities,
          );
      ref.read(appStoreProvider.notifier).applySaleReturn(sale, quantities);
      return reference;
    } on ApiException catch (error) {
      if (error.statusCode != 401 || !allowTokenRefresh) rethrow;
      await ref.read(authControllerProvider.notifier).refreshAccessToken();
      return _createSaleReturn(
        sale: sale,
        quantities: quantities,
        allowTokenRefresh: false,
      );
    }
  }

  Future<List<SaleReturnRecord>> saleReturns() async => ref
      .read(backendRepositoryProvider)
      .saleReturns(accessToken: await _token());

  Map<String, Product>? _productsSavedDuringRefresh;

  void _applySavedProducts(List<Product> products) {
    final store = ref.read(appStoreProvider.notifier);
    if (products.length == 1) {
      store.upsertProduct(products.single);
    } else if (products.isNotEmpty) {
      store.upsertProducts(products);
    }
    for (final product in products) {
      _productsSavedDuringRefresh?[product.id] = product;
    }
  }

  Future<Product> createProduct(
    ProductDraft draft, {
    bool quick = false,
    bool reloadCatalog = true,
  }) async {
    final repository = ref.read(backendRepositoryProvider);
    final product = await _saveProductWithSessionRetry(
      (token) => repository.createProduct(
        accessToken: token,
        draft: draft,
        quick: quick,
      ),
    );
    _applySavedProducts([product]);
    if (reloadCatalog) {
      ref.invalidateSelf();
    }
    return product;
  }

  Future<LookupOption> createUnit({
    required String name,
    required String shortName,
    required bool allowDecimal,
  }) async {
    final unit = await ref
        .read(backendRepositoryProvider)
        .createUnit(
          accessToken: await _token(),
          name: name,
          shortName: shortName,
          allowDecimal: allowDecimal,
        );
    ref.read(appStoreProvider.notifier).addUnit(unit);
    return unit;
  }

  Future<void> _reloadCategories() async {
    final categories = await ref
        .read(backendRepositoryProvider)
        .categories(await _token());
    ref.read(appStoreProvider.notifier).replaceCategories(categories);
  }

  Future<void> createCategory({
    required String name,
    String nameAr = '',
    String? parentId,
  }) async {
    await ref
        .read(backendRepositoryProvider)
        .createCategory(
          accessToken: await _token(),
          name: name,
          nameAr: nameAr,
          parentId: parentId,
        );
    await _reloadCategories();
  }

  Future<void> updateCategory({
    required String id,
    required String name,
    String nameAr = '',
  }) async {
    await ref
        .read(backendRepositoryProvider)
        .updateCategory(
          accessToken: await _token(),
          id: id,
          name: name,
          nameAr: nameAr,
        );
    await _reloadCategories();
  }

  Future<void> deleteCategory({
    required String id,
    String? replacementId,
  }) async {
    await ref
        .read(backendRepositoryProvider)
        .deleteCategory(
          accessToken: await _token(),
          id: id,
          replacementId: replacementId,
        );
    await _reloadCategories();
  }

  Future<bool> checkSku(String sku, {String? excludeProductId}) async => ref
      .read(backendRepositoryProvider)
      .checkSku(
        accessToken: await _token(),
        sku: sku,
        excludeProductId: excludeProductId,
      );

  Future<void> deleteProduct(Product product) async {
    await ref
        .read(backendRepositoryProvider)
        .deleteProduct(await _token(), product.id);
    ref.read(appStoreProvider.notifier).removeProduct(product.id);
  }

  Future<void> updateProductStatus(Product product, bool active) async {
    final updated = await ref
        .read(backendRepositoryProvider)
        .updateProductStatus(
          accessToken: await _token(),
          product: product,
          active: active,
        );
    ref.read(appStoreProvider.notifier).upsertProduct(updated);
  }

  Future<Product> removeProductImage(Product product) async {
    final updated = await ref
        .read(backendRepositoryProvider)
        .removeProductImage(accessToken: await _token(), product: product);
    ref.read(appStoreProvider.notifier).upsertProduct(updated);
    return updated;
  }

  Future<Product> updateProduct(Product product, ProductDraft draft) async {
    final repository = ref.read(backendRepositoryProvider);
    final updated = await _saveProductWithSessionRetry(
      (token) => repository.updateProduct(
        accessToken: token,
        product: product,
        draft: draft,
      ),
    );
    _applySavedProducts([updated]);
    return updated;
  }

  Future<Product> _saveProductWithSessionRetry(
    Future<Product> Function(String token) save,
  ) async {
    final token = await _token();
    try {
      return await save(token);
    } on ApiException catch (error) {
      if (error.statusCode != 401) rethrow;
      final current = ref.read(authControllerProvider).asData?.value;
      final refreshed =
          current != null && current.isNotEmpty && current != token
          ? current
          : await ref
                .read(authControllerProvider.notifier)
                .refreshAccessToken();
      return save(refreshed);
    }
  }

  Future<List<Product>> bulkUpdateProducts({
    required List<Product> products,
    String? categoryId,
    String? locationId,
    int? sellingPrice,
  }) async {
    final updated = await ref
        .read(backendRepositoryProvider)
        .bulkUpdateProducts(
          accessToken: await _token(),
          products: products,
          categoryId: categoryId,
          locationId: locationId,
          sellingPrice: sellingPrice,
        );
    _applySavedProducts(updated);
    return updated;
  }

  Future<List<Product>> importProducts(List<int> bytes, String fileName) async {
    final imported = await ref
        .read(backendRepositoryProvider)
        .importProducts(
          accessToken: await _token(),
          bytes: bytes,
          fileName: fileName,
        );
    _applySavedProducts(imported);
    return imported;
  }

  Future<bool> updateAllowOverselling(bool enabled) async {
    var token = await _token();
    try {
      final value = await ref
          .read(apiProvider)
          .updateFlutterPosOverselling(token, enabled);
      ref.read(appStoreProvider.notifier).setAllowOverselling(value);
      return value;
    } on ApiException catch (error) {
      if (error.statusCode != 401) rethrow;
      token = await ref
          .read(authControllerProvider.notifier)
          .refreshAccessToken();
      final value = await ref
          .read(apiProvider)
          .updateFlutterPosOverselling(token, enabled);
      ref.read(appStoreProvider.notifier).setAllowOverselling(value);
      return value;
    }
  }

  Future<BusinessSettings> updateBusinessSettings({
    required String name,
    String? taxNumber,
    InvoiceIdentitySettings? invoiceIdentity,
  }) async {
    var token = await _token();
    try {
      final settings = await ref
          .read(apiProvider)
          .updateBusinessSettings(
            accessToken: token,
            name: name,
            taxNumber: taxNumber,
            invoiceIdentity: invoiceIdentity,
          );
      ref.read(appStoreProvider.notifier).updateBusinessSettings(settings);
      return settings;
    } on ApiException catch (error) {
      if (error.statusCode != 401) rethrow;
      token = await ref
          .read(authControllerProvider.notifier)
          .refreshAccessToken();
      final settings = await ref
          .read(apiProvider)
          .updateBusinessSettings(
            accessToken: token,
            name: name,
            taxNumber: taxNumber,
            invoiceIdentity: invoiceIdentity,
          );
      ref.read(appStoreProvider.notifier).updateBusinessSettings(settings);
      return settings;
    }
  }

  Future<String> _token() async {
    var token = await ref.read(authControllerProvider.future);
    if (token == 'offline-local-session') {
      ref.invalidate(authControllerProvider);
      token = await ref.read(authControllerProvider.future);
    }
    if (token == 'offline-local-session') {
      throw StateError('The backend is unavailable; continue in offline mode.');
    }
    if (token == null || token.isEmpty) {
      throw const ApiException('Your session has expired. Please sign in.');
    }
    return token;
  }
}

Map<String, dynamic> _decodeStartupCatalog(String raw) =>
    jsonDecode(raw) as Map<String, dynamic>;

String _encodeStartupCatalog(Map<String, dynamic> payload) =>
    jsonEncode(payload);
