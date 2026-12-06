import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import '../../../apis/api.dart';
import '../../../shared/models/entities.dart';
import '../../../core/network/api_provider.dart';
import '../domain/backend_repository.dart';

final backendRepositoryProvider = Provider<BackendRepository>(
  (ref) => EazyErpBackendRepository(ref.watch(apiProvider)),
);

class StartupSyncFailure extends ApiException {
  StartupSyncFailure(this.step, this.elapsed, Object cause)
    : occurredAt = DateTime.now().toUtc(),
      category = switch (cause) {
        TimeoutException() => 'Timeout',
        http.ClientException() => 'Network request failed',
        ApiException(:final statusCode) when statusCode != null =>
          'HTTP $statusCode',
        ApiException() || FormatException() => 'Invalid API response',
        _ => 'Unexpected sync error',
      },
      super(
        'Startup sync failed while loading $step.',
        statusCode: cause is ApiException ? cause.statusCode : null,
      );

  final String step, category;
  final Duration elapsed;
  final DateTime occurredAt;
}

class EazyErpBackendRepository implements BackendRepository {
  const EazyErpBackendRepository(this._api);
  final Api _api;

  @override
  Future<List<Category>> categories(String accessToken) =>
      _api.categories(accessToken);

  Future<T> _retryStartupLookup<T>(Future<T> Function() load) async {
    try {
      return await load();
    } catch (error) {
      final retryable =
          error is http.ClientException ||
          error is TimeoutException ||
          error is ApiException &&
              const {502, 503, 504}.contains(error.statusCode);
      if (!retryable) rethrow;
      await Future<void>.delayed(const Duration(milliseconds: 500));
      return load();
    }
  }

  @override
  Future<void> createCategory({
    required String accessToken,
    required String name,
    String nameAr = '',
    String? parentId,
  }) => _api.createCategory(
    accessToken: accessToken,
    name: name,
    nameAr: nameAr,
    parentId: parentId,
  );

  @override
  Future<void> updateCategory({
    required String accessToken,
    required String id,
    required String name,
    String nameAr = '',
  }) => _api.updateCategory(
    accessToken: accessToken,
    id: id,
    name: name,
    nameAr: nameAr,
  );

  @override
  Future<void> deleteCategory({
    required String accessToken,
    required String id,
    String? replacementId,
  }) => _api.deleteCategory(
    accessToken: accessToken,
    id: id,
    replacementId: replacementId,
  );

  @override
  Future<bool> checkSku({
    required String accessToken,
    required String sku,
    String? excludeProductId,
  }) => _api.checkSku(
    accessToken: accessToken,
    sku: sku,
    excludeProductId: excludeProductId,
  );

  @override
  Future<void> deleteProduct(String accessToken, String id) =>
      _api.deleteProduct(accessToken, id);

  @override
  Future<Product> updateProductStatus({
    required String accessToken,
    required Product product,
    required bool active,
  }) => _api.updateProductStatus(
    accessToken: accessToken,
    product: product,
    active: active,
  );

  @override
  Future<Product> removeProductImage({
    required String accessToken,
    required Product product,
  }) => _api.removeProductImage(accessToken: accessToken, product: product);

  @override
  Future<LookupOption> createUnit({
    required String accessToken,
    required String name,
    required String shortName,
    required bool allowDecimal,
  }) => _api.createUnit(
    accessToken: accessToken,
    name: name,
    shortName: shortName,
    allowDecimal: allowDecimal,
  );

  @override
  Future<BackendSnapshot> load(
    String accessToken, {
    List<Product>? cachedProducts,
    List<Customer>? cachedCustomers,
    void Function(String kind, List<Map<String, dynamic>> rows)?
    onCatalogLoaded,
  }) async {
    Future<List<T>> catalog<T>(
      String kind,
      Future<List<Map<String, dynamic>>> Function(String) fetch,
      List<T> Function(List<Map<String, dynamic>>) decode,
    ) async {
      final rows = await _retryStartupLookup(() => fetch(accessToken));
      final result = decode(rows);
      onCatalogLoaded?.call(kind, rows);
      return result;
    }

    Future<T> loadStep<T>(
      String step,
      Future<T> Function() load, {
      bool retry = true,
    }) async {
      final stopwatch = Stopwatch()..start();
      try {
        return await (retry ? _retryStartupLookup(load) : load());
      } catch (error) {
        throw StartupSyncFailure(step, stopwatch.elapsed, error);
      }
    }

    final results = await Future.wait<Object>([
      loadStep('categories', () => categories(accessToken)),
      loadStep('locations', () => _api.locations(accessToken)),
      loadStep('payment options', () => _api.paymentOptions(accessToken)),
      loadStep('business details', () => _api.businessDetails(accessToken)),
      loadStep('user profile', () => _api.loggedInUser(accessToken)),
      loadStep('units', () => _api.units(accessToken)),
      loadStep('taxes', () => _optionalTaxes(accessToken)),
      loadStep('brands', () => _api.brands(accessToken)),
      if (cachedProducts != null)
        Future.value(cachedProducts)
      else
        loadStep(
          'products',
          () => catalog(
            'products',
            _api.productCatalogRows,
            _api.decodeCatalogProducts,
          ),
          retry: false,
        ),
      if (cachedCustomers != null)
        Future.value(cachedCustomers)
      else
        loadStep(
          'customers',
          () => catalog(
            'customers',
            _api.customerCatalogRows,
            _api.decodeCatalogCustomers,
          ),
          retry: false,
        ),
    ], eagerError: true);
    return BackendSnapshot(
      products: results[8] as List<Product>,
      categories: results[0] as List<Category>,
      customers: results[9] as List<Customer>,
      sales: const [],
      locations: results[1] as List<BusinessLocation>,
      paymentOptions: results[2] as List<PaymentOption>,
      business: results[3] as BusinessProfile,
      user: results[4] as UserProfile,
      profitLoss: const ProfitLoss(
        totalSales: 0,
        totalPurchases: 0,
        totalExpenses: 0,
        grossProfit: 0,
        netProfit: 0,
      ),
      stockItems: const [],
      units: results[5] as List<LookupOption>,
      taxes: results[6] as List<LookupOption>,
      brands: results[7] as List<LookupOption>,
    );
  }

  Future<List<LookupOption>> _optionalTaxes(String accessToken) async {
    try {
      return await _api.taxes(accessToken);
    } on ApiException catch (error) {
      // Cashiers can sell products whose tax is already included in the
      // catalog without being allowed to manage tax rates. Treat that
      // permission boundary as unavailable supporting data instead of
      // blocking the entire POS bootstrap.
      if (error.statusCode == 403) return const [];
      rethrow;
    }
  }

  @override
  Future<BackendInsights> loadInsights(
    String accessToken,
    List<Product> products,
    List<Customer> customers,
  ) async {
    final results = await Future.wait<Object>([
      _api.sales(accessToken, products, customers),
      _api.profitLoss(accessToken),
    ]);
    return BackendInsights(
      sales: results[0] as List<Sale>,
      stockItems: const [],
      profitLoss: results[1] as ProfitLoss,
    );
  }

  @override
  Future<Product> createProduct({
    required String accessToken,
    required ProductDraft draft,
    bool quick = false,
  }) =>
      _api.createProduct(accessToken: accessToken, draft: draft, quick: quick);

  @override
  Future<Product> updateProduct({
    required String accessToken,
    required Product product,
    required ProductDraft draft,
  }) => _api.updateProduct(
    accessToken: accessToken,
    product: product,
    draft: draft,
  );

  @override
  Future<List<Product>> bulkUpdateProducts({
    required String accessToken,
    required List<Product> products,
    String? categoryId,
    String? locationId,
    int? sellingPrice,
  }) => _api.bulkUpdateProducts(
    accessToken: accessToken,
    products: products,
    categoryId: categoryId,
    locationId: locationId,
    sellingPrice: sellingPrice,
  );

  @override
  Future<List<Product>> importProducts({
    required String accessToken,
    required List<int> bytes,
    required String fileName,
  }) => _api.importProducts(
    accessToken: accessToken,
    bytes: bytes,
    fileName: fileName,
  );

  @override
  Future<Customer> createCustomer({
    required String accessToken,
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
    String payTermType = '',
    String shippingAddress = '',
    String position = '',
  }) => _api.createCustomer(
    accessToken: accessToken,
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

  @override
  Future<Customer> customerDetail({
    required String accessToken,
    required String id,
  }) => _api.customerDetail(accessToken, id);

  @override
  Future<Customer> updateCustomer({
    required String accessToken,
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
    String payTermType = '',
    String shippingAddress = '',
    String position = '',
  }) => _api.updateCustomer(
    accessToken: accessToken,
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

  @override
  Future<CreatedSale> createSale({
    required String accessToken,
    required String locationId,
    required String cashRegisterId,
    required Customer customer,
    required List<CartLine> lines,
    required String paymentMethod,
    List<PaymentAllocation> payments = const [],
    required int total,
    required int grossDiscount,
    required String clientTransactionId,
    bool isCreditSale = false,
    bool isKitchenOrder = false,
    String? orderTaxId,
    String? serviceTypeId,
    String grossDiscountType = 'fixed',
    double grossDiscountRate = 0,
    bool isQuotation = false,
    String? quotationValidityDate,
    String? quotationTerms,
    String? quotationAttention,
    String? quotationDeliveryDate,
    String? quotationInvoiceDate,
    String? vehicleNumber,
    String? quotationAdvancePayment,
    QuotationAdvanceDraft? quotationAdvance,
    CustomerAdvance? customerAdvance,
  }) async {
    final json = await _api.createSale(
      accessToken: accessToken,
      locationId: locationId,
      cashRegisterId: cashRegisterId,
      customer: customer,
      lines: lines,
      paymentMethod: paymentMethod,
      payments: payments,
      total: total,
      grossDiscount: grossDiscount,
      clientTransactionId: clientTransactionId,
      isCreditSale: isCreditSale,
      isKitchenOrder: isKitchenOrder,
      orderTaxId: orderTaxId,
      serviceTypeId: serviceTypeId,
      grossDiscountType: grossDiscountType,
      grossDiscountRate: grossDiscountRate,
      isQuotation: isQuotation,
      quotationValidityDate: quotationValidityDate,
      quotationTerms: quotationTerms,
      quotationAttention: quotationAttention,
      quotationDeliveryDate: quotationDeliveryDate,
      quotationInvoiceDate: quotationInvoiceDate,
      vehicleNumber: vehicleNumber,
      quotationAdvancePayment: quotationAdvancePayment,
      quotationAdvance: quotationAdvance,
      customerAdvance: customerAdvance,
    );
    final advanceJson = json['customer_advance'];
    return CreatedSale(
      id:
          (json['transaction_id'] ??
                  json['server_transaction_id'] ??
                  json['id'])
              ?.toString() ??
          '',
      invoiceNo:
          json['official_invoice_no']?.toString() ??
          json['invoice_no']?.toString() ??
          '',
      invoicePdfUrl: json['invoice_pdf_url']?.toString() ?? '',
      idempotentReplay:
          json['idempotent_replay'] == true ||
          json['idempotent_replay']?.toString() == '1',
      kitchenPrintJobsUrl: json['kitchen_print_jobs_url']?.toString(),
      customerAdvance: advanceJson is Map
          ? CustomerAdvance(
              id: (advanceJson['id'] as num?)?.toInt() ?? 0,
              reference: advanceJson['reference']?.toString() ?? '',
              amount: advanceJson['amount']?.toString() ?? '0.00',
              remaining: advanceJson['remaining']?.toString() ?? '0.00',
              zatcaStatus: advanceJson['zatca_status']?.toString() ?? '',
            )
          : null,
    );
  }

  @override
  Future<CustomerAdvancePage> customerAdvances({
    required String accessToken,
    required int contactId,
    required int locationId,
    int page = 1,
    int perPage = 100,
  }) => _api.customerAdvances(
    accessToken,
    contactId: contactId,
    locationId: locationId,
    page: page,
    perPage: perPage,
  );

  @override
  Future<CustomerAdvance> syncCustomerAdvance({
    required String accessToken,
    required int id,
  }) => _api.syncCustomerAdvance(accessToken, id);

  @override
  Future<String> createSaleReturn({
    required String accessToken,
    required Sale sale,
    required Map<String, int> quantities,
  }) async {
    final result = await _api.createSaleReturn(
      accessToken: accessToken,
      sale: sale,
      quantities: quantities,
    );
    return result['id']?.toString() ??
        result['invoice_no']?.toString() ??
        result['ref_no']?.toString() ??
        '';
  }

  @override
  Future<List<SaleReturnRecord>> saleReturns({required String accessToken}) =>
      _api.saleReturns(accessToken);
}
