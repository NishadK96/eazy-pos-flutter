import 'config.dart';

abstract final class ApiEndPoints {
  static const loginUrl = '${Config.baseUrl}/connector/api/login';
  static const authLoginUrl = '${Config.baseUrl}/connector/api/auth/login';
  static const authSessionsUrl =
      '${Config.baseUrl}/connector/api/auth/sessions';
  static String authSessionActivateUrl(String id) =>
      '$authSessionsUrl/$id/activate';
  static String authSessionUrl(String id) => '$authSessionsUrl/$id';
  static const authContextUrl = '${Config.baseUrl}/connector/api/auth/context';
  static const authLogoutUrl = '${Config.baseUrl}/connector/api/auth/logout';
  static const authLogoutDeviceUrl =
      '${Config.baseUrl}/connector/api/auth/logout-device';
  static const windowsAppUpdateUrl =
      '${Config.baseUrl}/connector/api/app-updates/windows';
  static const webAuthBootstrapUrl =
      '${Config.baseUrl}/connector/web-auth/bootstrap';
  static const webAuthLoginUrl = '${Config.baseUrl}/connector/web-auth/login';
  static const webAuthSessionsUrl =
      '${Config.baseUrl}/connector/web-auth/sessions';
  static String webAuthSessionActivateUrl(String id) =>
      '$webAuthSessionsUrl/$id/activate';
  static String webAuthSessionUrl(String id) => '$webAuthSessionsUrl/$id';
  static const webAuthLogoutUrl = '${Config.baseUrl}/connector/web-auth/logout';
  static const webAuthLogoutDeviceUrl =
      '${Config.baseUrl}/connector/web-auth/logout-device';
  static const productsUrl = '${Config.baseUrl}/connector/api/product';
  static const productWritesUrl = '${Config.baseUrl}/connector/api/products';
  static const quickProductUrl =
      '${Config.baseUrl}/connector/api/products/save_quick_product';
  static const bulkProductsUrl =
      '${Config.baseUrl}/connector/api/products/bulk-update';
  static const importProductsUrl =
      '${Config.baseUrl}/connector/api/import-products/store';
  static const unitsUrl = '${Config.baseUrl}/connector/api/unit';
  static const taxesUrl = '${Config.baseUrl}/connector/api/tax';
  static String taxUrl(String id) => '$taxesUrl/$id';
  static const brandsUrl = '${Config.baseUrl}/connector/api/brand';
  static const categoriesUrl = '${Config.baseUrl}/connector/api/taxonomy';
  static String categoryUrl(String id) => '$categoriesUrl/$id';
  static const categoryReorderUrl = '$categoriesUrl/reorder';
  static String productUrl(String id) => '$productWritesUrl/$id';
  static String productStatusUrl(String id) => '$productWritesUrl/$id/status';
  static String productImageUrl(String id) => '$productWritesUrl/$id/image';
  static const productSkuCheckUrl = '$productWritesUrl/check-sku';
  static const customersUrl = '${Config.baseUrl}/connector/api/contactapi';
  static const salesUrl = '${Config.baseUrl}/connector/api/sell';
  static String quotationAdvancePaymentMethodsUrl(String locationId) =>
      '${Config.baseUrl}/connector/api/business-location/${Uri.encodeComponent(locationId)}/quotation-advance-payment-methods';
  static const quotationsUrl = '${Config.baseUrl}/connector/api/quotations';
  static String saleUrl(String id) => '$salesUrl/$id';
  static const saleReturnsUrl = '${Config.baseUrl}/connector/api/sell-return';
  static const saleReturnsListUrl =
      '${Config.baseUrl}/connector/api/list-sell-return';
  static const locationsUrl =
      '${Config.baseUrl}/connector/api/business-location';
  static const paymentMethodsUrl =
      '${Config.baseUrl}/connector/api/payment-methods';
  static const paymentAccountsUrl =
      '${Config.baseUrl}/connector/api/payment-accounts';
  static const businessDetailsUrl =
      '${Config.baseUrl}/connector/api/business-details';
  static const businessSettingsUrl =
      '${Config.baseUrl}/connector/api/business-settings';
  static const invoiceLayoutsUrl =
      '${Config.baseUrl}/connector/api/invoice-layouts';
  static const invoiceTemplateDesignsUrl =
      '${Config.baseUrl}/connector/api/invoice-template-designs';
  static const restaurantTablesUrl = '${Config.baseUrl}/connector/api/table';
  static const modifierGroupsUrl =
      '${Config.baseUrl}/connector/api/modifier-groups';
  static String modifierGroupUrl(String id) => '$modifierGroupsUrl/$id';
  static String productModifierGroupsUrl(String productId) =>
      '$productWritesUrl/$productId/modifier-groups';
  static String productModifierGroupsReorderUrl(String productId) =>
      '${productModifierGroupsUrl(productId)}/reorder';
  static String modifierOptionsReorderUrl(String groupId) =>
      '${modifierGroupUrl(groupId)}/options/reorder';
  static String invoiceLayoutPreviewUrl(String layoutId) =>
      '$invoiceLayoutsUrl/$layoutId/preview';
  static String invoiceLayoutOfflineConfigUrl(String layoutId) =>
      '$invoiceLayoutsUrl/$layoutId/offline-config';
  static String locationInvoiceLayoutUrl(String locationId) =>
      '${Config.baseUrl}/connector/api/business-location/$locationId/invoice-layout';
  static String locationInvoiceIdentityUrl(String locationId) =>
      '${Config.baseUrl}/connector/api/business-location/$locationId/invoice-identity';
  static String restaurantSettingsUrl(String locationId) =>
      '${Config.baseUrl}/connector/api/business-location/$locationId/restaurant-settings';
  static String kitchenTemplatePreviewUrl(String locationId, String template) =>
      '${Config.baseUrl}/connector/api/business-location/$locationId/kitchen-templates/$template/preview';
  static String kitchenPrinterOptionsUrl(String locationId) =>
      '${Config.baseUrl}/connector/api/business-location/$locationId/kitchen-printer-options';
  static String kitchenPrinterRoutesUrl(String locationId) =>
      '${Config.baseUrl}/connector/api/business-location/$locationId/kitchen-printer-routes';
  static String kitchenPrinterRouteUrl(String locationId, String routeId) =>
      '${kitchenPrinterRoutesUrl(locationId)}/$routeId';
  static String kitchenPrintJobsUrl(String locationId) =>
      '${Config.baseUrl}/connector/api/business-location/$locationId/kitchen-print-jobs';
  static String transactionKitchenPrintJobsUrl(String transactionId) =>
      '${Config.baseUrl}/connector/api/transactions/$transactionId/kitchen-print-jobs';
  static String kitchenPrintJobStatusUrl(String jobId) =>
      '${Config.baseUrl}/connector/api/kitchen-print-jobs/$jobId/status';
  static String saleInvoicePdfUrl(String transactionId) =>
      '${Config.baseUrl}/connector/api/sell/$transactionId/pdf';
  static const loggedInUserUrl =
      '${Config.baseUrl}/connector/api/user/loggedin';
  static const usersUrl = '${Config.baseUrl}/connector/api/user';
  static const serviceTypesUrl =
      '${Config.baseUrl}/connector/api/types-of-service';
  static const activeSubscriptionUrl =
      '${Config.baseUrl}/connector/api/active-subscription';
  static const profitLossUrl =
      '${Config.baseUrl}/connector/api/profit-loss-report';
  static const stockReportUrl =
      '${Config.baseUrl}/connector/api/product-stock-report';
  static const offlineBootstrapUrl =
      '${Config.baseUrl}/connector/api/pos-sync/bootstrap';
  static const offlineChangesUrl =
      '${Config.baseUrl}/connector/api/pos-sync/changes';
  static const offlineSalesSyncUrl =
      '${Config.baseUrl}/connector/api/offline-sales/sync';
  static String reportUrl(String report) =>
      '${Config.baseUrl}/connector/api/reports/$report';
  static const purchaseOrdersUrl =
      '${Config.baseUrl}/connector/api/purchase-orders';
  static const purchasesUrl = '${Config.baseUrl}/connector/api/purchases';
  static const purchaseReturnsUrl =
      '${Config.baseUrl}/connector/api/purchase-returns';
  static const vouchersUrl =
      '${Config.baseUrl}/connector/api/accounting/vouchers';
  static String voucherUrl(int id) => '$vouchersUrl/$id';
  static const voucherOptionsUrl = '$vouchersUrl/options';
  static const voucherContactsUrl = '$vouchersUrl/contacts';
  static const voucherDuesUrl = '$vouchersUrl/dues';
  static const voucherConfigurationUrl = '$vouchersUrl/configuration';
  static const customerAdvancesUrl =
      '${Config.baseUrl}/connector/api/accounting/customer-advances';
  static String customerAdvanceSyncUrl(int id) =>
      '$customerAdvancesUrl/$id/sync';
  static const cashRegisterUrl =
      '${Config.baseUrl}/connector/api/cash-register';
  static const cashRegisterOpenUrl = '$cashRegisterUrl/open';
  static const cashRegisterCurrentUrl = '$cashRegisterUrl/current';
  static String cashRegisterCashInUrl(String id) =>
      '$cashRegisterUrl/$id/cash-in';
  static String cashRegisterCashOutUrl(String id) =>
      '$cashRegisterUrl/$id/cash-out';
  static String cashRegisterCloseUrl(String id) => '$cashRegisterUrl/$id/close';
  static String cashRegisterSummaryUrl(String id) =>
      '$cashRegisterUrl/$id/summary';
  static const zatcaStatusUrl = '${Config.baseUrl}/connector/api/zatca/status';
  static String zatcaOnboardingUrl(String locationId) =>
      '${Config.baseUrl}/connector/api/zatca/onboarding/$locationId';
  static String zatcaInvoiceUrl(String saleId) =>
      '${Config.baseUrl}/connector/api/zatca/invoices/$saleId';
  static const zatcaInvoicesUrl =
      '${Config.baseUrl}/connector/api/zatca/invoices';
  static const zatcaInvoicesBulkSyncUrl = '$zatcaInvoicesUrl/syncBulk';
  static const zatcaReturnsUrl =
      '${Config.baseUrl}/connector/api/zatca/returns';
  static const zatcaReturnsBulkSyncUrl = '$zatcaReturnsUrl/syncBulk';
  static String zatcaReturnUrl(String returnId) => '$zatcaReturnsUrl/$returnId';
  static String zatcaInvoiceSyncUrl(String saleId) =>
      '${zatcaInvoiceUrl(saleId)}/sync';
  static String zatcaReturnSyncUrl(String returnId) =>
      '${zatcaReturnUrl(returnId)}/sync';
  static String zatcaReturnQrUrl(String returnId) =>
      '${zatcaReturnUrl(returnId)}/qr';
  static String zatcaReturnXmlUrl(String returnId) =>
      '${zatcaReturnUrl(returnId)}/xml';
  static String zatcaReturnPdfUrl(String returnId) =>
      '${zatcaReturnUrl(returnId)}/pdf';
  static String zatcaInvoiceQrUrl(String saleId) =>
      '${zatcaInvoiceUrl(saleId)}/qr';
  static String zatcaInvoiceXmlUrl(String saleId) =>
      '${zatcaInvoiceUrl(saleId)}/xml';
  static String zatcaInvoicePdfUrl(String saleId) =>
      '${zatcaInvoiceUrl(saleId)}/pdf';
  static const zatcaSettingsUrl =
      '${Config.baseUrl}/connector/api/zatca/settings';
  static const zatcaSyncSummaryUrl =
      '${Config.baseUrl}/connector/api/zatca/sync-summary';
}
