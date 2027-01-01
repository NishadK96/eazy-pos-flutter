import '../../kitchen/application/print_diagnostics.dart';
import 'dart:async';
import 'package:intl/intl.dart';
import 'package:flutter/foundation.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:printing/printing.dart';

import '../../../apis/api.dart';
import '../../../core/network/api_provider.dart';
import '../../../shared/models/entities.dart';
import '../../auth/auth_controller.dart';
import '../../kitchen/application/checkout_timing_stub.dart'
    if (dart.library.io) '../../kitchen/application/checkout_timing_io.dart';
import '../../printers/application/printer_document_service.dart';
import '../../printers/application/android_bluetooth_printer.dart';
import '../../printers/domain/printer_settings.dart';
import '../../store/app_store.dart';
import '../../zatca/presentation/zatca_controller.dart';
import '../../offline_pos/domain/provisional_receipt_qr.dart';
import '../../offline_pos/presentation/offline_pos_controller.dart';
import '../domain/invoice_layout_entities.dart';
import '../data/offline_invoice_layout_repository.dart';
import '../application/offline_ar_receipt.dart';
import '../application/issued_arabic_receipt.dart';
import '../application/connector_receipt_layout.dart';
import '../application/receipt_logo_dither.dart';
import '../application/offline_template_catalog.dart';

final offlineInvoiceLayoutRepositoryProvider = Provider(
  (_) => OfflineInvoiceLayoutRepository(),
);

final invoiceLayoutControllerProvider =
    AsyncNotifierProvider<InvoiceLayoutController, ErpInvoiceLayoutCatalog?>(
      InvoiceLayoutController.new,
    );

final invoiceDesignsProvider = FutureProvider<List<ErpInvoiceDesign>>(
  (ref) => ref.read(invoiceLayoutControllerProvider.notifier).designs(),
);

final selectedOfflineInvoiceTemplateProvider = FutureProvider<String>((ref) {
  return ref
      .read(invoiceLayoutControllerProvider.notifier)
      .selectedOfflineTemplateId();
});

final offlineProvisionalLayoutsProvider = FutureProvider.family<
    (List<ErpInvoiceLayout>, String?), String>((ref, locationId) async {
  final repository = ref.watch(offlineInvoiceLayoutRepositoryProvider);
  final scoped = await repository.loadCatalog(locationId, 'pos');
  final layouts = <ErpInvoiceLayout>[];
  for (final layout in scoped?.layouts ?? const <ErpInvoiceLayout>[]) {
    final bundle = await repository.loadLayout(locationId, 'pos', layout.id);
    if (_isSupportedProvisional(bundle?.manifest['provisional_render'])) {
      layouts.add(layout);
    }
  }
  return (layouts, await repository.selectedProvisionalLayout(locationId));
});

bool _isSupportedProvisional(Object? spec) =>
    spec is Map<String, dynamic> &&
    spec['contract'] == 'connector-provisional-layout' &&
    spec['contract_version'] == 1 &&
    const {
      'arabic-compact@1', 'arabic-simple-80mm@1', 'sup-bilingual-aren-80mm@1',
    }.contains(spec['design_version']);

class InvoiceLayoutController extends AsyncNotifier<ErpInvoiceLayoutCatalog?> {
  String _locationId = '';
  String _documentType = 'pos';
  final Map<String, ErpInvoicePdf> _salePdfCache = {};

  @override
  Future<ErpInvoiceLayoutCatalog?> build() async {
    final locations = ref.watch(
      appStoreProvider.select((state) => state.locations),
    );
    if (locations.isEmpty) return null;
    if (_locationId.isEmpty ||
        !locations.any((location) => location.id == _locationId)) {
      _locationId = locations.first.id;
    }
    return _load();
  }

  Future<void> selectLocation(String locationId) async {
    if (locationId == _locationId) return;
    _locationId = locationId;
    ref.invalidate(selectedOfflineInvoiceTemplateProvider);
    await refresh();
  }

  Future<void> selectDocumentType(String documentType) async {
    if (documentType == _documentType) return;
    _documentType = documentType;
    ref.invalidate(selectedOfflineInvoiceTemplateProvider);
    await refresh();
  }

  Future<void> refresh() async {
    state = const AsyncLoading();
    state = await AsyncValue.guard(_load);
  }

  Future<int> downloadOfflinePosLayouts(String locationId) async {
    await _prepareOfflineQrIdentity(locationId);
    if (ref.read(authControllerProvider).asData?.value ==
        'offline-local-session') {
      await ref.read(authControllerProvider.notifier).refreshAccessToken();
    }
    final catalog = await _authorized(
      (token) => ref
          .read(apiProvider)
          .invoiceLayouts(
            accessToken: token,
            locationId: locationId,
            documentType: 'pos',
          ),
    );
    await _cacheOfflineLayouts(catalog);
    final provider = offlineProvisionalLayoutsProvider(locationId);
    ref.invalidate(provider);
    final (layouts, _) = await ref.read(provider.future);
    if (layouts.isEmpty) {
      throw const ApiException(
        'ERP returned no supported offline layouts with all required assets for this location.',
      );
    }
    return layouts.length;
  }

  String? _qrBusiness(String locationId) {
    final active = ref.read(authControllerProvider.notifier).activeProfile?.businessId;
    final prepared = ref.read(offlinePosControllerProvider).asData?.value.context;
    if (active != null && active.isNotEmpty) return active;
    return prepared?.locationId == locationId ? prepared?.businessId : null;
  }

  String _offlineQrKey(String business, String locationId) =>
      'offline_phase_one_qr.v2.$business.$locationId';

  (String, String)? _identityOf(BusinessProfile? business) {
    if (business == null) return null;
    final seller = [
      business.nameAr,
      business.name,
      business.nameEn,
    ].map((name) => name.trim()).firstWhere(
      (name) => name.isNotEmpty,
      orElse: () => '',
    );
    final vat = business.taxNumber.trim();
    if (seller.isEmpty || !RegExp(r'^3[0-9]{13}3$').hasMatch(vat)) {
      return null;
    }
    return (seller, vat);
  }

  Future<void> _prepareOfflineQrIdentity(String locationId) async {
    void log(String outcome) {
      if (checkoutTimingEnabled) {
        writeCheckoutTiming(
          '${DateTime.now().toUtc().toIso8601String()} | '
          'offline_qr_prepare location=$locationId | $outcome',
        );
      }
    }
    String errorKind(Object error) {
      final code = error is ApiException ? error.statusCode : null;
      return code == null ? error.runtimeType.toString() : 'http_$code';
    }
    var stage = 'cache_open';
    try {
      final preferences = await SharedPreferences.getInstance();
      final businessId = _qrBusiness(locationId);
      if (businessId == null || businessId.isEmpty) return;
      final key = _offlineQrKey(businessId, locationId);
      stage = 'authentication';
      if (ref.read(authControllerProvider).asData?.value ==
          'offline-local-session') {
        await ref.read(authControllerProvider.notifier).refreshAccessToken();
      }
      stage = 'zatca_status';
      final status = await _authorized(
        (token) => ref.read(apiProvider).zatcaStatus(token),
      );
      if (status.locations.any(
        (location) => location.id == locationId && location.configured,
      )) {
        await preferences.remove(key);
        log('result=skipped reason=phase2_location');
        return;
      }
      if (status.installed &&
          status.subscriptionEnabled &&
          !status.locations.any((location) => location.id == locationId)) {
        await preferences.remove(key);
        log('result=skipped reason=location_absent_from_zatca_status');
        return;
      }

      var source = 'erp_business_details';
      (String, String)? identity;
      try {
        final business = await _authorized(
          (token) => ref.read(apiProvider).businessDetails(token),
        );
        identity = _identityOf(business);
        if (identity == null) {
          log('result=lookup_incomplete reason=seller_name_or_vat_invalid');
        }
      } catch (error) {
        log('result=lookup_failed reason=business_details_${errorKind(error)}');
      }
      if (identity == null) {
        identity = _identityOf(ref.read(appStoreProvider).business);
        source = 'current_erp_business_profile';
      }
      if (identity == null) {
        log('result=failed reason=no_valid_seller_name_and_vat');
        return;
      }
      if (_qrBusiness(locationId) != businessId) return;
      stage = 'cache_write';
      final seller = [identity.$1, identity.$2];
      if (!listEquals(preferences.getStringList(key), seller) &&
          !await preferences.setStringList(key, seller)) {
        log('result=failed reason=cache_write_failed');
        return;
      }
      log('result=cached source=$source');
    } catch (error) {
      log('result=failed reason=${stage}_${errorKind(error)}');
    }
  }

  Future<String?> _offlinePhaseOneQr(Sale sale, String locationId, {
    void Function(String)? onReceiptTiming,
  }) async {
    final preferences = await SharedPreferences.getInstance();
    final businessId = _qrBusiness(locationId);
    final prepared = ref.read(offlinePosControllerProvider).asData?.value.context;
    if (businessId == null || businessId.isEmpty || prepared?.businessId != businessId ||
        prepared?.locationId != locationId) return null;
    final key = _offlineQrKey(businessId, locationId);
    final status = ref.read(zatcaControllerProvider).asData?.value;
    if (status != null) {
      final phase2 = status.locations.any((l) => l.id == locationId && l.configured);
      if (phase2 || (status.installed && status.subscriptionEnabled &&
          !status.locations.any((l) => l.id == locationId))) {
        await preferences.remove(key);
        onReceiptTiming?.call(phase2 ? 'phase1_qr_reason=phase2_location' : 'phase1_qr_reason=location_missing');
        return null;
      }
    }
    var identity = preferences.getStringList(key);
    // Apply the same eligibility checks as online preparation.
    if (status != null && identity == null) {
      final seller = _identityOf(ref.read(appStoreProvider).business);
      if (seller != null) {
        identity = [seller.$1, seller.$2];
        await preferences.setStringList(key, identity);
      }
    }
    if (identity == null || identity.length != 2) {
      onReceiptTiming?.call('phase1_qr_reason=seller_identity_not_prepared');
      return null;
    }
    final currentVat = ref.read(appStoreProvider).business?.taxNumber.trim();
    if (currentVat?.isNotEmpty == true && currentVat != identity[1]) {
      onReceiptTiming?.call('phase1_qr_reason=seller_vat_mismatch');
      return null;
    }
    final qr = phaseOneReceiptQrData(sale, identity[0], identity[1]);
    if (qr == null) {
      final reason = sale.customer.isBusiness
          ? 'business_customer'
          : sale.status != 'final'
          ? 'sale_not_final'
          : 'invalid_seller_identity_or_sale_totals';
      onReceiptTiming?.call('phase1_qr_reason=$reason');
    }
    return qr;
  }

  Future<List<ErpInvoiceDesign>> designs() => _authorized(
    (token) => ref.read(apiProvider).invoiceTemplateDesigns(token),
  );

  Future<ErpInvoicePdf> previewDesign(String design) => _authorized(
    (token) => ref.read(apiProvider).previewInvoiceDesign(token, design),
  );

  Future<String> selectedOfflineTemplateId() async {
    final repository = ref.read(offlineInvoiceLayoutRepositoryProvider);
    final selected = _documentType == 'pos'
        ? await repository.selectedProvisionalLayout(_locationId)
        : null;
    if (selected != null) return selected;
    final bundle = await repository.load(_locationId, _documentType);
    return (bundle?.manifest['layout'] as Map?)?['id']?.toString() ??
        OfflineTemplateCatalog.presets.first.id;
  }

  static const billingFallbackSelection = 'billing-fallback';

  Future<void> selectBillingFallback() async {
    final locationId = _locationId;
    if (locationId.isEmpty || _documentType != 'pos') return;
    await ref.read(offlineInvoiceLayoutRepositoryProvider)
        .selectProvisionalLayout(locationId, billingFallbackSelection);
    ref.invalidate(selectedOfflineInvoiceTemplateProvider);
    ref.invalidate(offlineProvisionalLayoutsProvider(locationId));
  }

  Future<void> selectOfflineTemplate(String presetId, {String? locationId}) async {
    final repository = ref.read(offlineInvoiceLayoutRepositoryProvider);
    final target = locationId ?? _locationId;
    if (locationId != null || _documentType == 'pos') {
      await repository.selectProvisionalLayout(target, presetId);
      ref.invalidate(offlineProvisionalLayoutsProvider(target));
    } else {
      await repository.save(
        OfflineTemplateCatalog.bundle(target, _documentType, presetId: presetId),
      );
    }
    ref.invalidate(selectedOfflineInvoiceTemplateProvider);
  }

  Future<ErpInvoicePdf> previewOfflineTemplate(String presetId) async {
    final preset = OfflineTemplateCatalog.presets.firstWhere(
      (item) => item.id == presetId,
      orElse: () => OfflineTemplateCatalog.presets.first,
    );
    return _renderOfflinePreview(
      OfflineTemplateCatalog.bundle(
        _locationId,
        _documentType,
        presetId: preset.id,
      ),
      fileName: '${preset.name} sample.pdf',
    );
  }

  Future<ErpInvoicePdf?> previewOfflineLayout(ErpInvoiceLayout layout) async {
    OfflineTemplatePreset? preset;
    for (final candidate in OfflineTemplateCatalog.presets) {
      if (candidate.id == layout.id ||
          (layout.rendererProfile.isNotEmpty &&
              candidate.profile == layout.rendererProfile)) {
        preset = candidate;
        break;
      }
    }
    if (preset != null) {
      return _renderOfflinePreview(
        OfflineTemplateCatalog.bundle(
          _locationId,
          _documentType,
          presetId: preset.id,
        ),
        fileName: '${layout.name} sample.pdf',
      );
    }
    final cached = await ref
        .read(offlineInvoiceLayoutRepositoryProvider)
        .loadLayout(_locationId, _documentType, layout.id);
    if (cached == null) return null;
    return _renderOfflinePreview(cached, fileName: '${layout.name} sample.pdf');
  }

  Future<ErpInvoicePdf> _renderOfflinePreview(
    OfflineInvoiceLayoutBundle bundle, {
    required String fileName,
  }) async {
    final store = ref.read(appStoreProvider);
    final now = DateTime.now();
    final sale = Sale(
      localId: 'offline-template-preview',
      invoiceNo: 'SAMPLE-001',
      createdAt: now,
      updatedAt: now,
      customer: const Customer(id: 'walk-in', name: 'Walk-in Customer'),
      items: const [
        CartLine(
          product: Product(
            id: 'sample-product',
            name: 'Sample Product',
            nameEn: 'Sample Product',
            nameAr: 'منتج تجريبي',
            sku: 'SKU-1000',
            barcode: 'SKU-1000',
            categoryId: 'sample',
            purchasePrice: 3000,
            sellingPrice: 5000,
            stock: 10,
            minimumStock: 0,
            variationId: 'sample-variation',
            taxPercent: 15,
          ),
        ),
      ],
      paymentMethod: 'cash',
      total: 5750,
      tax: 750,
      discount: 0,
      syncStatus: SyncStatus.pending,
      paymentStatus: 'paid',
      locationId: _locationId,
      payments: const [PaymentAllocation(method: 'cash', amount: 5750)],
    );
    late final Uint8List bytes;
    try {
      bytes = await PrinterDocumentService.offlineLayoutReceipt(
        sale,
        bundle,
        fallbackBusinessName: store.business?.name ?? 'Eazy POS',
        fallbackVatNumber: store.business?.taxNumber ?? '',
      );
    } catch (error, stackTrace) {
      debugPrint('Offline invoice preview generation failed: $error');
      debugPrintStack(stackTrace: stackTrace);
      rethrow;
    }
    return ErpInvoicePdf(bytes: bytes, fileName: fileName);
  }

  Future<void> assign(String? layoutId, {String? design}) async {
    final previous = state.asData?.value;
    state = const AsyncLoading();
    try {
      final catalog = await _authorized(
        (token) => ref
            .read(apiProvider)
            .assignInvoiceLayout(
              accessToken: token,
              locationId: _locationId,
              layoutId: layoutId,
              design: design,
              documentType: _documentType,
            ),
      );
      _salePdfCache.clear();
      state = AsyncData(catalog);
      await _cacheOfflineLayouts(catalog);
    } catch (error, stackTrace) {
      state = previous == null
          ? AsyncError(error, stackTrace)
          : AsyncData(previous);
      Error.throwWithStackTrace(error, stackTrace);
    }
  }

  Future<ErpInvoicePdf> preview(String layoutId, {String? transactionId}) =>
      _authorized(
        (token) => ref
            .read(apiProvider)
            .previewInvoiceLayout(
              accessToken: token,
              layoutId: layoutId,
              locationId: _locationId,
              documentType: _documentType,
              transactionId: transactionId,
            ),
      );

  Future<bool> canPilotIssuedReceipt(PrinterSettings settings, String locationId) async {
    if (!const bool.fromEnvironment('CONNECTOR_RECEIPT_PILOT') ||
        kIsWeb ||
        !const [TargetPlatform.android, TargetPlatform.windows]
            .contains(defaultTargetPlatform)) {
      return false;
    }
    final routes = _routesForSale(settings, locationId: locationId);
    if (routes.length != 1) return false;
    final route = routes.single;
    if (route.locationId != locationId || !route.isConfigured ||
        (defaultTargetPlatform == TargetPlatform.android &&
            route.printerUrl != AndroidBluetoothPrinter.sunmiUrl)) {
      return false;
    }
    var catalog = state.value;
    if (catalog?.locationId != locationId || catalog?.documentType != 'pos') {
      try {
        catalog = await ref.read(offlineInvoiceLayoutRepositoryProvider)
            .loadCatalog(locationId, 'pos');
      } catch (_) {
        catalog = null;
      }
    }
    if (catalog?.locationId == locationId && catalog?.documentType == 'pos') {
      final selected = catalog?.selectedLayout;
      if (selected != null && selected.id != route.layoutId) return false;
      if (selected != null) {
        final width = ConnectorReceiptLayout.designs[selected.design];
        if (width != null && route.paperFormat == 'thermal_${width}mm') {
          return true;
        }
      }
    }
    const legacyId = String.fromEnvironment('CONNECTOR_RECEIPT_LAYOUT_ID');
    return legacyId.isNotEmpty && route.layoutId == legacyId &&
        route.paperFormat == 'thermal_80mm';
  }

  Future<Uint8List?> _issuedAsset(
    String saleId, Map<String, dynamic> asset,
    Map<String, Uint8List>? preloaded,
    void Function(String)? timing,
  ) async {
    final hash = asset['sha256'];
    if (hash is! String || !RegExp(r'^[0-9a-f]{64}$').hasMatch(hash)) return null;
    bool verifies(Uint8List bytes) =>
        (asset['size_bytes'] == null || asset['size_bytes'] == bytes.length) &&
        sha256.convert(bytes).toString() == hash;

    final repository = ref.read(offlineInvoiceLayoutRepositoryProvider);
    final cached = await repository.loadIssuedAsset(hash) ?? preloaded?[asset['id']];
    if (cached != null && verifies(cached)) {
      timing?.call('receipt_asset_cache=hit id=${asset['id']}');
      return cached;
    }
    final url = asset['url'];
    if (url is! String || url.isEmpty) return null;
    try {
      final bytes = await _authorized((token) =>
          ref.read(apiProvider).issuedReceiptAsset(token, saleId, url));
      if (!verifies(bytes)) return null;
      timing?.call('receipt_asset_cache=miss id=${asset['id']}');
      try {
        await repository.saveIssuedAsset(hash, bytes);
      } catch (_) {
        // A verified download can still be used when disk storage fails.
      }
      return bytes;
    } catch (_) {
      return null;
    }
  }

  Future<bool> printSale({
    required Sale sale,
    VoidCallback? onPdfReady,
    Map<String, dynamic>? issuedReceipt,
    bool lookupIssuedReceipt = false,
    void Function(String)? onReceiptTiming,
    required String businessName,
    required PrinterSettings settings,
    Printer? printer,
    Iterable<Printer>? printers,
    bool arabic = false,
  }) async {
    final tag = PrintDiagnostics.tag(sale.serverId ?? sale.localId);
    void trace(String event) {
      if (checkoutTimingEnabled) writeCheckoutTiming('$tag | $event');
    }
    trace('receipt start');
    if (sale.serverId != null) {
      final locationId = sale.locationId.isNotEmpty
          ? sale.locationId
          : _locationId;
      final enabledRoutes = _routesForSale(settings, locationId: locationId);
      if (lookupIssuedReceipt && issuedReceipt == null &&
          !sale.customer.isBusiness && await canPilotIssuedReceipt(settings, locationId)) {
        try {
          issuedReceipt = await _authorized((token) => ref.read(apiProvider)
              .issuedSaleReceipt(token, transactionId: sale.serverId!));
        } catch (_) {
          onReceiptTiming?.call('receipt lookup unavailable');
        }
      }
      final receipt = issuedReceipt;
      final matchingReceipt = receipt != null &&
          receipt['server_transaction_id'].toString() == sale.serverId &&
          receipt['location_id'].toString() == locationId ? receipt : null;
      final issuedLayoutId = matchingReceipt == null
          ? null : ConnectorReceiptLayout.issuedLayoutId(matchingReceipt);
      final renderer = matchingReceipt == null ? null : ConnectorReceiptLayout(matchingReceipt);
      if (matchingReceipt?['state'] == 'pending') {
        throw StateError('The official receipt is pending. Try reprinting when ready.');
      }
      if (matchingReceipt?['state'] == 'failed') {
        throw StateError('The official receipt needs review.');
      }
      onReceiptTiming?.call(
        'selected_routes=${enabledRoutes.map((route) => '${route.paperFormat}:${route.layoutId}').join(',')} '
        'issued_layout=${issuedLayoutId ?? 'missing'}',
      );
      if (enabledRoutes.isNotEmpty) {
        final incomplete = enabledRoutes
            .where((route) => !route.isConfigured)
            .map((route) => route.paperFormat)
            .join(', ');
        if (incomplete.isNotEmpty) {
          throw StateError(
            'Automatic invoice printing is not fully configured for: '
            '$incomplete. Select both an ERP layout and a physical printer.',
          );
        }
        final failures = <String>[];
        var printedAny = false;
        final aliasCopies = <String, int>{};
        for (final route in enabledRoutes) {
          if (AndroidBluetoothPrinter.isInnerAlias(
                Printer(url: route.printerUrl, name: route.printerName),
              ) && route.copies > (aliasCopies[route.layoutId] ?? 0)) {
            aliasCopies[route.layoutId] = route.copies;
          }
        }
        final nativeLayouts = {
          for (final route in enabledRoutes)
            if (route.printerUrl == AndroidBluetoothPrinter.sunmiUrl)
              route.layoutId,
        };
        for (final route in enabledRoutes) {
          if (nativeLayouts.contains(route.layoutId) &&
              AndroidBluetoothPrinter.isInnerAlias(
                Printer(url: route.printerUrl, name: route.printerName),
              )) {
            trace('receipt alias skipped');
            continue;
          }
          try {
            Uint8List? localBytes;
            if (renderer != null && renderer.supports(route.layoutId, route.paperFormat)) {
              try {
                onReceiptTiming?.call('local render started design=${renderer.design}');
                final cached = await ref.read(offlineInvoiceLayoutRepositoryProvider)
                    .loadLayout(locationId, 'pos', route.layoutId);
                localBytes = await renderer.pdf((asset) =>
                    _issuedAsset(sale.serverId!, asset, cached?.assets, onReceiptTiming));
                onReceiptTiming?.call('path=local receipt rendered');
              } catch (error) {
                onReceiptTiming?.call('local render failed type=${error.runtimeType}');
              }
            } else if (matchingReceipt != null &&
                matchingReceipt['local_render'] == null &&
                route.paperFormat == 'thermal_80mm' &&
                IssuedArabicReceipt.supports(matchingReceipt, route.layoutId)) {
              try {
                onReceiptTiming?.call('local render started');
                final manifest = matchingReceipt['layout'] as Map;
                final assets = _descriptorList(manifest['assets']);
                Uint8List? logo;
                if (assets.isNotEmpty) {
                  final cached = await ref
                      .read(offlineInvoiceLayoutRepositoryProvider)
                      .loadLayout(locationId, 'pos', route.layoutId);
                  final candidate = cached?.assets['logo'];
                  if (candidate == null ||
                      assets.any((asset) =>
                          sha256.convert(candidate).toString() != asset['sha256'])) {
                    throw const FormatException('Issued logo is not cached.');
                  }
                  logo = candidate;
                }
                localBytes = await IssuedArabicReceipt.pdf(matchingReceipt, logo: logo);
                onReceiptTiming?.call('path=local receipt rendered');
              } catch (_) {
                onReceiptTiming?.call('local render failed');
                // The issued PDF can still be used before print submission.
              }
            }
            if (localBytes == null) {
              final assets = issuedReceipt?['layout'];
              final pinnedAssets = assets is Map ? assets['assets'] : null;
              onReceiptTiming?.call(
                'path=pdf layout=${route.layoutId} receipt_present=${issuedReceipt != null} '
                'asset_count=${pinnedAssets is List ? pinnedAssets.length : 0}',
              );
            }
            final file = localBytes != null ? null : await _receiptPdfForRoute(
              sale.serverId!, route.layoutId, matchingReceipt, issuedLayoutId);
            onPdfReady?.call();
            final destination = Printer(
              url: route.printerUrl,
              name: route.printerName.isEmpty
                  ? route.printerUrl
                  : route.printerName,
            );
            final aliasCount = aliasCopies[route.layoutId] ?? 0;
            final copies = route.printerUrl == AndroidBluetoothPrinter.sunmiUrl &&
                    aliasCount > route.copies ? aliasCount : route.copies;
            for (var copy = 0; copy < copies; copy++) {
              trace('receipt copy=${copy + 1}/$copies');
              onReceiptTiming?.call('printer preparation started');
              final printed = await PrinterDocumentService.printPdfBytes(
                localBytes ?? file!.bytes,
                name: file?.fileName ?? 'Receipt ${sale.serverId}.pdf',
                printer: destination,
                format: PrinterDocumentService.formatForPaperMetadata(
                  route.paperFormat,
                  route.paperWidthMm,
                ),
                fitThermalPrintableWidth: route.paperFormat.startsWith(
                  'thermal_',
                ),
              );
              if (!printed) {
                throw StateError('The printer rejected the print job.');
              }
              trace('receipt accepted');
              printedAny = true;
            }
          } catch (error) {
            trace('receipt failed');
            failures.add('${_routeLabel(route)}: $error');
          }
        }
        if (failures.isNotEmpty) {
          throw StateError(
            '${printedAny ? 'Some invoice routes printed, but ' : ''}'
            '${failures.join(' | ')}',
          );
        }
        return printedAny;
      }
    }
    final destinations = [if (printer != null) printer, ...?printers];
    final externalAndroid = AndroidBluetoothPrinter.supported &&
        destinations.isNotEmpty &&
        destinations.every((device) =>
            AndroidBluetoothPrinter.handles(device) &&
            device.url != AndroidBluetoothPrinter.sunmiUrl &&
            !AndroidBluetoothPrinter.isInnerAlias(device));
    final file = await salePdf(
      sale: sale,
      businessName: businessName,
      settings: settings,
      arabic: arabic,
      onReceiptTiming: onReceiptTiming,
      preferCachedErpLayout: externalAndroid,
    );
    final profile = sale.customer.isBusiness
        ? 'billing-business'
        : 'billing-retail';
    onPdfReady?.call();
    final width = file.paperWidthMm;
    final format = width != null
        ? PrinterDocumentService.formatForPaperMetadata(
            width == 210 ? 'a4' : 'thermal_${width}mm', width,
          )
        : sale.serverId == null
        ? OfflineArabicReceipt.pageFormat
        : PrinterDocumentService.formatFor(
            settings.paperSizes[profile] ?? '80mm',
          );
    final result = await PrinterDocumentService.printPdfBytes(
      file.bytes,
      name: file.fileName,
      printer: printer,
      printers: printers,
      format: format,
      fitThermalPrintableWidth: true,
      useWindowsDriver: file.useWindowsDriver,
      onTiming: (stage) {
        if (stage.startsWith('destinations=')) trace(stage);
        onReceiptTiming?.call(stage);
      },
    );
    trace(result ? 'receipt accepted' : 'receipt failed');
    return result;
  }

  Future<bool> previewSale({
    required Sale sale,
    required String businessName,
    required PrinterSettings settings,
    bool arabic = false,
  }) async {
    if (sale.serverId != null) {
      final file = await _finalizedSalePdf(sale.serverId!);
      return PrinterDocumentService.previewPdfBytes(
        file.bytes,
        name: file.fileName,
      );
    }
    final file = await salePdf(
      sale: sale,
      businessName: businessName,
      settings: settings,
      arabic: arabic,
    );
    return PrinterDocumentService.previewPdfBytes(
      file.bytes,
      name: file.fileName,
      format: OfflineArabicReceipt.pageFormat,
    );
  }

  Future<ErpInvoicePdf> quotationPdf(String transactionId) => _authorized(
    (token) => ref.read(apiProvider).quotationPdf(token, transactionId),
  );

  Future<ErpInvoicePdf> salePdf({
    required Sale sale,
    required String businessName,
    required PrinterSettings settings,
    bool arabic = false,
    bool preferCachedErpLayout = false,
    void Function(String)? onReceiptTiming,
  }) async {
    if (sale.serverId != null) {
      final saleId = sale.serverId!;
      return _finalizedSalePdf(saleId);
    }
    final locationId = sale.locationId.isEmpty ? _locationId : sale.locationId;
    const documentType = 'pos';
    final repository = ref.read(offlineInvoiceLayoutRepositoryProvider);
    final preferredId = await repository.selectedProvisionalLayout(locationId);
    onReceiptTiming?.call(
      'offline location=$locationId requested_layout=${preferredId ?? 'default'}',
    );
    final profile = sale.customer.isBusiness ? 'billing-business' : 'billing-retail';
    // The ERP dropdown displays Default when a saved billing fallback is active.
    final cachedDefault = preferCachedErpLayout &&
            preferredId == billingFallbackSelection
        ? await _cachedBusinessLayout(repository, locationId)
        : null;
    final useCachedDefault = cachedDefault != null &&
        (_isSupportedProvisional(cachedDefault.manifest['provisional_render']) ||
            cachedDefault.rendererProfile.isNotEmpty);
    if (useCachedDefault) {
      onReceiptTiming?.call('offline default ERP layout preferred over billing fallback');
    }
    if (preferredId == billingFallbackSelection && !useCachedDefault &&
        settings.templateFor(profile) != PrinterTemplate.erp) {
      final size = settings.paperSizes[profile] ?? '80mm';
      final logo = await _fallbackLogo(cachedDefault);
      if (preferCachedErpLayout) {
        onReceiptTiming?.call(logo == null ? 'fallback logo unavailable' : 'fallback logo cached');
      }
      onReceiptTiming?.call('offline template=${settings.templateFor(profile)} paper=$size');
      return ErpInvoicePdf(
        bytes: await PrinterDocumentService.receipt(
          sale, businessName, settings, PrinterDocumentService.formatFor(size),
          arabic: arabic,
          logo: logo,
        ),
        fileName: 'Receipt ${sale.invoiceNo}.pdf',
        paperWidthMm: switch (size) {'58mm' => 58, '80mm' => 80, _ => 210},
      );
    }
    final isBundled = OfflineTemplateCatalog.presets.any((preset) => preset.id == preferredId);
    final preferred = preferredId == null || isBundled
        ? null
        : await repository.loadLayout(locationId, documentType, preferredId);
    if (preferredId != null && !isBundled &&
        preferredId != billingFallbackSelection &&
        !_isSupportedProvisional(preferred?.manifest['provisional_render'])) {
      onReceiptTiming?.call('offline layout unavailable; using fallback');
    }
    final offlineLayout = isBundled
        ? OfflineTemplateCatalog.bundle(locationId, documentType, presetId: preferredId!)
        : (_isSupportedProvisional(preferred?.manifest['provisional_render'])
            ? preferred : null) ??
        (useCachedDefault ? cachedDefault : null) ??
        await repository.load(locationId, documentType) ??
        OfflineTemplateCatalog.bundle(locationId, documentType);
    onReceiptTiming?.call('QR start');
    final phaseOneQr = await _offlinePhaseOneQr(
      sale,
      locationId,
      onReceiptTiming: onReceiptTiming,
    );
    onReceiptTiming?.call(phaseOneQr == null ? 'QR unavailable' : 'QR included');
    final anasThermal = !kIsWeb &&
        (defaultTargetPlatform == TargetPlatform.windows ||
            defaultTargetPlatform == TargetPlatform.android) &&
        usesAnasThermalProfile(
          offlineLayout.manifest,
          currentBusinessId: ref.read(offlinePosControllerProvider).value?.context?.businessId,
        );
    final layoutId = (offlineLayout.manifest['layout'] as Map?)?['id'];
    final provisional = await _renderProvisional(
      sale, offlineLayout, arabic: arabic, phaseOneQr: phaseOneQr,
      anasThermal: anasThermal,
      onTiming: onReceiptTiming,
    );
    onReceiptTiming?.call(
      'offline layout=${layoutId ?? 'default'} renderer=${provisional != null ? 'structured' : offlineLayout.rendererProfile} '
      'phase1_qr=${phaseOneQr != null ? 'included' : 'unavailable'}',
    );
    if (provisional != null) {
      final spec = offlineLayout.manifest['provisional_render'] as Map;
      final width = (spec['paper'] as Map?)?['paper_width_mm'];
      return ErpInvoicePdf(
        bytes: provisional,
        useWindowsDriver: anasThermal && defaultTargetPlatform == TargetPlatform.windows,
        fileName: 'Receipt ${sale.invoiceNo}.pdf',
        paperWidthMm: width is num ? width.toInt() : null,
      );
    }
    final store = ref.read(appStoreProvider);
    final manifest = offlineLayout.manifest;
    final business = manifest['business'] is Map
        ? Map<String, dynamic>.from(manifest['business'] as Map)
        : const <String, dynamic>{};
    final identity = manifest['invoice_identity'] is Map
        ? Map<String, dynamic>.from(manifest['invoice_identity'] as Map)
        : const <String, dynamic>{};
    final arabicBusinessName = store.business?.nameAr.trim().isNotEmpty == true
        ? store.business!.nameAr.trim()
        : '${business['name_ar'] ?? ''}'.trim();
    final cachedBusinessName =
        '${business['name_en'] ?? business['name'] ?? ''}'.trim();
    final cachedVat =
        '${identity['vat_number'] ?? business['tax_number'] ?? ''}'.trim();
    final bytes = offlineLayout.rendererProfile.isNotEmpty
        ? await PrinterDocumentService.offlineLayoutReceipt(
            sale,
            offlineLayout,
            arabic: arabic,
            phaseOneQr: phaseOneQr,
            fallbackBusinessName: arabicBusinessName.isNotEmpty
                ? arabicBusinessName
                : businessName == 'Eazy POS' && cachedBusinessName.isNotEmpty
                ? cachedBusinessName
                : businessName,
            fallbackVatNumber: store.business?.taxNumber.isNotEmpty == true
                ? store.business!.taxNumber
                : cachedVat,
          )
        : await OfflineArabicReceipt.pdf(
            sale: sale,
            businessName: arabicBusinessName.isNotEmpty
                ? arabicBusinessName
                : businessName == 'Eazy POS' && cachedBusinessName.isNotEmpty
                ? cachedBusinessName
                : businessName,
            vatNumber: store.business?.taxNumber.isNotEmpty == true
                ? store.business!.taxNumber
                : cachedVat,
            cashierName: store.user?.name ?? '',
            layout: offlineLayout,
            phaseOneQr: phaseOneQr,
          );
    return ErpInvoicePdf(
      bytes: bytes,
      fileName: 'Invoice ${sale.invoiceNo}.pdf',
      paperWidthMm: switch ((manifest['page'] as Map?)?['width_mm']) {
        58 => 58,
        80 => 80,
        _ => null,
      },
    );
  }

  static String? _logoHash;
  static Future<Uint8List>? _logoPixels;

  static Future<Uint8List> _anasLogo(String hash, Uint8List bytes) async {
    if (_logoHash == hash && _logoPixels != null) return _logoPixels!;
    final work = compute(ditherReceiptLogo, bytes);
    _logoHash = hash;
    _logoPixels = work;
    try {
      return await work;
    } catch (_) {
      if (identical(work, _logoPixels)) _logoPixels = null;
      rethrow;
    }
  }

  Future<void> warmThermalLogo() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
    try {
      final context = (await ref.read(offlinePosControllerProvider.future)).context;
      if (!ref.mounted || context == null || context.businessId.isEmpty || context.locationId.isEmpty) return;
      final token = ref.read(authControllerProvider).asData?.value;
      if (token != null && token != 'offline-local-session' && _qrBusiness(context.locationId) == context.businessId) {
        unawaited(_prepareOfflineQrIdentity(context.locationId));
      }
      final repository = ref.read(offlineInvoiceLayoutRepositoryProvider);
      final bundle = context.businessId == '70' && context.locationId == '74'
          ? await repository.loadLayout(context.locationId, 'pos', '102')
          : await repository.load(context.locationId, 'pos');
      final logo = bundle?.assets['logo'];
      if (bundle == null || logo == null || !usesAnasThermalProfile(bundle.manifest, currentBusinessId: context.businessId)) return;
      await _anasLogo(sha256.convert(logo).toString(), logo);
    } catch (_) {
      // The print path retries if preparation is unavailable.
    }
  }

  final _verifiedProvisionalHashes = Expando<String>();

  Future<OfflineInvoiceLayoutBundle?> _cachedBusinessLayout(
    OfflineInvoiceLayoutRepository repository,
    String locationId,
  ) async {
    try {
      final businessId = _qrBusiness(locationId);
      if (businessId == null || businessId.isEmpty || locationId.isEmpty) return null;
      final bundle = await repository.load(locationId, 'pos');
      if (bundle == null || bundle.locationId != locationId ||
          bundle.documentType != 'pos' || _qrBusiness(locationId) != businessId) {
        return null;
      }
      final business = bundle.manifest['business'];
      if (business is! Map || business['id']?.toString() != businessId) return null;
      return bundle;
    } catch (_) {
      return null;
    }
  }

  Future<Uint8List?> _fallbackLogo(OfflineInvoiceLayoutBundle? bundle) async {
    if (bundle == null) return null;
    try {
      final logo = bundle.assets['logo'];
      if (logo == null || logo.isEmpty) return null;
      if (usesAnasThermalProfile(bundle.manifest, currentBusinessId: _qrBusiness(bundle.locationId))) {
        return await _anasLogo(sha256.convert(logo).toString(), logo);
      }
      return logo;
    } catch (_) {
      // An unavailable logo must not prevent an offline sale from printing.
      return null;
    }
  }

  Future<Uint8List?> _renderProvisional(
    Sale sale, OfflineInvoiceLayoutBundle bundle, {
    required bool arabic,
    String? phaseOneQr,
    required bool anasThermal,
    void Function(String)? onTiming,
  }) async {
    final spec = bundle.manifest['provisional_render'];
    if (sale.serverId != null ||
        sale.invoiceNo.isEmpty ||
        spec is! Map<String, dynamic> ||
        spec['contract'] != 'connector-provisional-layout' ||
        spec['contract_version'] != 1 ||
        spec['default_values'] is! Map<String, dynamic>) {
      return null;
    }

    String amount(int minor) => (minor / 100).toStringAsFixed(2);
    Map<String, dynamic> money(int minor) => {'text': '', 'money': amount(minor)};
    Map<String, dynamic> row(String name, num quantity, int price, int total) => {
      'name': name, 'quantity': quantity.toStringAsFixed(2),
      'price': money(price), 'total': money(total),
    };
    final payments = sale.payments.isNotEmpty
        ? sale.payments
        : [
            if (sale.paymentMethod.isNotEmpty && sale.paymentMethod != 'due' &&
                sale.paymentMethod != 'credit')
              PaymentAllocation(method: sale.paymentMethod, amount: sale.total),
          ];
    final paid = payments.fold(0, (total, payment) => total + payment.amount);
    final compactValues = {
      ...spec['default_values'] as Map<String, dynamic>,
      'invoice': sale.invoiceNo,
      'date': DateFormat('dd/MM/yyyy HH:mm').format(sale.createdAt.toLocal()),
      'cashier': ref.read(appStoreProvider).user?.name,
      'customer_address': sale.customer.address,
      'items': [
        for (final line in sale.items) ...[
          row(
            arabic && line.product.nameAr.isNotEmpty ? line.product.nameAr : line.product.name,
            line.quantity,
            line.unitPriceIncludingTax,
            line.total - (line.modifierUnitTotalIncludingTax * line.quantity).round(),
          ),
          for (final modifier in line.modifiers)
            row(
              modifier.name,
              modifier.quantity * line.quantity,
              modifier.priceIncludesTax ? modifier.unitPrice :
                  (modifier.unitPrice * (1 + line.product.taxPercent / 100)).round(),
              (((modifier.priceIncludesTax ? modifier.unitPrice :
                  (modifier.unitPrice * (1 + line.product.taxPercent / 100)).round()) *
                  modifier.quantity) * line.quantity).round(),
            ),
        ],
      ],
      'summary': {
        'total': money(sale.total),
        'vat': money(sale.tax),
        'tendered': money(paid),
        'change': money(paid > sale.total ? paid - sale.total : 0),
        'due': paid < sale.total ? money(sale.total - paid) : null,
        'payments': [
          for (final payment in payments)
            {'label': payment.method, 'amount': money(payment.amount)},
        ],
      },
    };
    final defaults = spec['default_values'] as Map<String, dynamic>;
    final cashier = ref.read(appStoreProvider).user?.name;
    final date = DateFormat('dd/MM/yyyy HH:mm').format(sale.createdAt.toLocal());
    final Map<String, dynamic> values;
    switch ((spec['design_version'], spec['provisional_reference_path'])) {
      case ('arabic-compact@1', 'invoice'):
        values = compactValues;
      case ('sup-bilingual-aren-80mm@1', 'meta.invoice_no'):
      case ('arabic-simple-80mm@1', 'meta.invoice_no'):
        final arabicSimple = spec['design_version'] == 'arabic-simple-80mm@1';
        values = {
          ...defaults,
          'meta': {
            ...defaults['meta'] as Map<String, dynamic>,
            'invoice_no': arabicSimple
                ? sale.offlinePrintRef ?? compactOfflineBillReference(sale.invoiceNo)
                : sale.invoiceNo,
            'date': date,
            'cashier': cashier,
          },
          'customer': {'name': sale.customer.name, 'address': sale.customer.address},
          'items': [
            for (final (index, line) in sale.items.indexed)
              {
                'number': (index + 1).toString(),
                'name': arabic && line.product.nameAr.isNotEmpty
                    ? line.product.nameAr : line.product.name,
                'quantity': line.quantity.toStringAsFixed(2),
                'unit_price': amount(line.unitPriceExcludingTax),
                'tax': amount(line.tax),
                'amount': amount(line.total),
                'note': line.itemNote,
                'modifiers': [
                  for (final modifier in line.modifiers)
                    if (arabicSimple)
                      {
                        'name': '${modifier.quantity} × ${modifier.name}',
                        'amount': amount((
                          modifier.unitPrice *
                          (modifier.priceIncludesTax ? 1 : 1 + line.product.taxPercent / 100) *
                          modifier.quantity * line.quantity
                        ).round()),
                      }
                    else
                      '${modifier.quantity} × ${modifier.name}',
                ],
              },
          ],
          'totals': {
            ...defaults['totals'] as Map<String, dynamic>,
            'subtotal': amount(sale.total - sale.tax + sale.discount),
            'discount': sale.discount == 0 ? null : amount(sale.discount),
            'vat': amount(sale.tax),
            'total': amount(sale.total),
          },
          'payment': {
            if (arabicSimple) 'total': amount(sale.total),
            'tenders': [
              for (final payment in payments)
                {'label': payment.method, 'amount': amount(payment.amount)},
            ],
            'change': paid > sale.total ? amount(paid - sale.total) : null,
            'due': paid < sale.total ? amount(sale.total - paid) : null,
          },
          if (!arabicSimple)
            'summary': {'item_count': 'Item Count: ${sale.items.length}'},
        };
      default:
        return null;
    }
    try {
      final renderer = ConnectorReceiptLayout.provisional(
        {...spec, 'values': values},
        phaseOneQr: phaseOneQr,
        anasThermal: anasThermal,
        offlineLogo: bundle.assets['logo'],
        useSimplifiedHeading: sale.status == 'final' && !sale.customer.isBusiness,
      )..onProductStyle = onTiming;
      return await renderer.pdf((asset) async {
            final bytes = bundle.assets[asset['id']];
            if (bytes == null || bytes.length != asset['size_bytes']) return null;
            final hash = _verifiedProvisionalHashes[bytes] ??
                sha256.convert(bytes).toString();
            if (hash != asset['sha256']) return null;
            _verifiedProvisionalHashes[bytes] = hash;
            if (anasThermal && asset['id'] == 'logo') {
              onTiming?.call(_logoHash == hash && _logoPixels != null ? 'Anas logo cache hit' : 'Anas logo cache miss');
              final printedLogo = await _anasLogo(hash, bytes);
              onTiming?.call('Anas logo clustered 203dpi');
              return printedLogo;
            }
            return bytes;
          }, verifiedHashes: _verifiedProvisionalHashes, onTiming: onTiming);
    } catch (_) {
      return null;
    }
  }

  Future<ErpInvoicePdf> _receiptPdfForRoute(
    String saleId, String routeLayoutId, Map<String, dynamic>? receipt,
    String? issuedLayoutId,
  ) async {
    final matches = issuedLayoutId == routeLayoutId;
    if (matches && receipt?['local_render'] != null && receipt?['state'] == 'ready') {
      try {
        return await _authorized((token) =>
            ref.read(apiProvider).issuedReceiptPdf(token, saleId));
      } catch (_) {
        // Older ERP versions can still serve their normal invoice PDF.
      }
    }
    return _finalizedSalePdf(saleId,
        invoiceLayoutId: matches ? null : routeLayoutId,
        retryWhenFinalizing: true);
  }

  Future<ErpInvoicePdf> _finalizedSalePdf(
    String saleId, {
    String? invoiceLayoutId,
    bool retryWhenFinalizing = false,
  }) async {
    final cacheKey = '$saleId|${invoiceLayoutId ?? 'default'}';
    final cachedFile = _salePdfCache[cacheKey];
    if (cachedFile != null) return cachedFile;
    late ErpInvoicePdf file;
    Object? lastError;
    final attempts = retryWhenFinalizing ? 3 : 1;
    for (var attempt = 0; attempt < attempts; attempt++) {
      try {
        file = await _authorized<ErpInvoicePdf>(
          (token) => ref
              .read(apiProvider)
              .finalizedSaleInvoicePdf(
                token,
                saleId,
                invoiceLayoutId: invoiceLayoutId,
              ),
        );
        lastError = null;
        break;
      } catch (error) {
        if (error is ApiException && error.statusCode == 403) {
          throw const ApiException(
            'ERP denied invoice PDF access (HTTP 403).',
            statusCode: 403,
          );
        }
        lastError = error;
        if (attempt + 1 < attempts) {
          await Future<void>.delayed(Duration(milliseconds: 500 << attempt));
        }
      }
    }
    if (lastError != null) throw lastError;
    _salePdfCache[cacheKey] = file;
    return file;
  }

  List<InvoicePrintRoute> _routesForSale(
    PrinterSettings settings, {
    required String locationId,
  }) {
    List<InvoicePrintRoute> atLocation(String candidate) => settings
        .invoicePrintRoutes
        .values
        .where(
          (route) =>
              route.locationId == candidate &&
              route.documentType == 'pos' &&
              route.enabled,
        )
        .toList(growable: false);

    var routes = atLocation(locationId);
    if (routes.isEmpty && _locationId.isNotEmpty && _locationId != locationId) {
      routes = atLocation(_locationId);
    }
    if (routes.isEmpty) {
      final posRoutes = settings.invoicePrintRoutes.values
          .where((route) => route.documentType == 'pos' && route.enabled)
          .toList(growable: false);
      final configuredLocations = posRoutes
          .map((route) => route.locationId)
          .toSet();
      // A workstation configured for only one location can safely recover
      // from older/local sale records that did not retain their location id.
      if (configuredLocations.length == 1) routes = posRoutes;
    }
    routes.sort(
      (left, right) => _routeOrder(
        left.paperFormat,
      ).compareTo(_routeOrder(right.paperFormat)),
    );
    return routes;
  }

  int _routeOrder(String format) => switch (format) {
    'a4' => 0,
    'thermal_80mm' => 1,
    'thermal_58mm' => 2,
    _ => 3,
  };

  String _routeLabel(InvoicePrintRoute route) => switch (route.paperFormat) {
    'a4' => 'A4 (${route.printerName})',
    'thermal_80mm' => 'Thermal 80 mm (${route.printerName})',
    'thermal_58mm' => 'Thermal 58 mm (${route.printerName})',
    _ => '${route.paperFormat} (${route.printerName})',
  };

  Future<ErpInvoiceLayoutCatalog> _load() async {
    try {
      final catalog = await _authorized(
        (token) => ref
            .read(apiProvider)
            .invoiceLayouts(
              accessToken: token,
              locationId: _locationId,
              documentType: _documentType,
            ),
      );
      if (ref.mounted) {
        unawaited(_cacheOfflineLayouts(catalog).catchError((Object _) {
          // A storage failure must not hide the online layout list.
        }));
      }
      return catalog;
    } catch (_) {
      final cached = await ref
          .read(offlineInvoiceLayoutRepositoryProvider)
          .loadCatalog(_locationId, _documentType);
      if (cached != null) return cached;
      return OfflineTemplateCatalog.catalog(_locationId, _documentType);
    }
  }

  final _cacheVersions = <(String, String), int>{};

  Future<void> _cacheOfflineLayouts(ErpInvoiceLayoutCatalog catalog) async {
    final key = (catalog.locationId, catalog.documentType);
    final version = (_cacheVersions[key] ?? 0) + 1;
    _cacheVersions[key] = version;
    bool current() => ref.mounted && _cacheVersions[key] == version;
    final repository = ref.read(offlineInvoiceLayoutRepositoryProvider);
    await repository.saveCatalog(catalog);
    if (!current()) return;
    final supported = catalog.layouts
        .where(
          (layout) =>
              layout.offlineSupported ||
              (catalog.documentType == 'pos' &&
                  const {
                    'arabic-compact',
                    'arabic-simple-80mm',
                    'sup-bilingual-aren-80mm',
                  }.contains(layout.design)) ||
              (const bool.fromEnvironment('CONNECTOR_RECEIPT_PILOT') &&
                  catalog.documentType == 'pos' &&
                  layout.id ==
                      const String.fromEnvironment(
                        'CONNECTOR_RECEIPT_LAYOUT_ID',
                      ) &&
                  layout.paperFormat == 'thermal_80mm'),
        )
        .toList(growable: false);
    if (supported.isEmpty) return;
    try {
      final bundles = await _authorized((token) async {
        final api = ref.read(apiProvider);
        return Future.wait(
          supported.map((layout) async {
            try {
              final manifest = await api.offlineInvoiceLayoutConfig(
                accessToken: token,
                layoutId: layout.id,
                locationId: catalog.locationId,
                documentType: catalog.documentType,
              );
              final cached = await repository.loadLayout(
                catalog.locationId,
                catalog.documentType,
                layout.id,
              );
              final revision =
                  (manifest['layout'] as Map?)?['revision']?.toString() ?? '';
              final provisional = manifest['provisional_render'];
              final provisionalAssets = _isSupportedProvisional(provisional) &&
                      provisional is Map
                  ? _descriptorList(provisional['assets'])
                  : const <Map<String, dynamic>>[];
              bool matchesAsset(Map<String, dynamic> asset, Uint8List? bytes) =>
                  bytes != null &&
                  asset['size_bytes'] == bytes.length &&
                  asset['sha256'] == sha256.convert(bytes).toString();
              if (cached != null &&
                  revision.isNotEmpty &&
                  cached.revision == revision &&
                  (cached.manifest['provisional_render'] == null) ==
                      (provisional == null) &&
                  provisionalAssets.every((asset) =>
                      matchesAsset(asset, cached.assets[asset['id']])) &&
                  _descriptorList(manifest['assets']).every((asset) =>
                      cached.assets.containsKey(asset['id']))) {
                return MapEntry(layout, cached);
              }
              final descriptors = <Map<String, dynamic>>[
                ..._descriptorList(manifest['assets']),
                ..._descriptorList((manifest['typography'] as Map?)?['assets']),
              ];
              final entries = await Future.wait(
                descriptors.map((descriptor) async {
                  final id = descriptor['id']?.toString() ?? '';
                  final url = descriptor['url']?.toString() ?? '';
                  if (id.isEmpty || url.isEmpty) return null;
                  try {
                    return MapEntry(
                      id,
                      await api.authenticatedAsset(token, url),
                    );
                  } catch (_) {
                    return null;
                  }
                }),
              );
              final assets = <String, Uint8List>{
                for (final entry in entries)
                  if (entry != null) entry.key: entry.value,
              };
              final verified = await Future.wait(provisionalAssets.map((asset) async {
                final id = asset['id'];
                final url = asset['url'];
                if (id is! String || url is! String) return null;
                final cachedBytes = cached?.assets[id];
                if (matchesAsset(asset, cachedBytes)) return MapEntry(id, cachedBytes!);
                try {
                  final bytes = await api.offlineInvoiceLayoutAsset(
                    token, layout.id, url,
                  );
                  return matchesAsset(asset, bytes) ? MapEntry(id, bytes) : null;
                } catch (_) {
                  return null;
                }
              }));
              if (provisionalAssets.indexed.any(
                (entry) => entry.$2['required'] == true && verified[entry.$1] == null,
              )) {
                if (cached != null) return MapEntry(layout, cached);
                manifest.remove('provisional_render');
              } else {
                assets.addEntries(verified.whereType<MapEntry<String, Uint8List>>());
              }
              return MapEntry(
                layout,
                OfflineInvoiceLayoutBundle(manifest: manifest, assets: assets),
              );
            } catch (_) {
              return null;
            }
          }),
        );
      });
      for (final entry
          in bundles
              .whereType<
                MapEntry<ErpInvoiceLayout, OfflineInvoiceLayoutBundle>
              >()) {
        if (!current()) return;
        await repository.save(
          entry.value,
          layoutId: entry.key.id,
          selected:
              entry.key.offlineSupported &&
              (entry.key.id == catalog.currentLayoutId || entry.key.isSelected),
        );
      }
    } catch (_) {
      // Refreshing offline caches is best effort and must never block normal
      // online layout or printing flows.
    }
    if (current() && catalog.documentType == 'pos') {
      ref.invalidate(offlineProvisionalLayoutsProvider(catalog.locationId));
    }
  }

  List<Map<String, dynamic>> _descriptorList(dynamic value) => value is List
      ? value
            .whereType<Map>()
            .map((item) => Map<String, dynamic>.from(item))
            .toList(growable: false)
      : const [];

  Future<T> _authorized<T>(Future<T> Function(String token) request) async {
    final auth = ref.read(authControllerProvider);
    final token =
        auth.asData?.value ?? await ref.read(authControllerProvider.future);
    if (token == null || token.isEmpty) {
      throw const ApiException('Your session has expired.');
    }
    try {
      return await request(token);
    } on ApiException catch (error) {
      if (!_isExpired(error)) rethrow;
      final refreshed = await ref
          .read(authControllerProvider.notifier)
          .refreshAccessToken();
      return request(refreshed);
    }
  }

  bool _isExpired(ApiException error) {
    final message = error.message.toLowerCase();
    return error.statusCode == 401 ||
        message.contains('access token has expired') ||
        message.contains('unauthenticated');
  }
}
